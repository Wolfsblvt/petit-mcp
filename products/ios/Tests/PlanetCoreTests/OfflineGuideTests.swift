import Foundation
import PlanetCore
import PlanetTools
import XCTest

private final class OfflineCatalogue: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
}

/// Answers a plain search with one entry, and a search in the Life Guide with its chapters.
private final class HowToCatalogue: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, let topic = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "q" })?.value,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let body: String
        if topic.hasPrefix("life guide ") {
            body = #"""
            {"chunks":[{"kind":"guide","title":"Life Guide: How do I cook?","path":"/guides/life-guide","text":"Use the counter."},
             {"kind":"guide","title":"Building: Fish Pond Mode","path":"/guides/building","text":"Place a pond."},
             {"kind":"guide","title":"Life Guide: How do I fish?","path":"/guides/life-guide","text":"1. Pick the rod. 2. note: wait for a bite."}]}
            """#
        } else if topic == "bond" {
            body = #"{"chunks":[{"kind":"guide","title":"Sample Bond guide","path":"/guides/sample-bond","text":"Share a meal."}]}"#
        } else {
            body = #"{"chunks":[{"kind":"critter","title":"Sample Fish","path":"/gallery/sample-fish","text":"It says \"hello: you\"!. category: fish; rarity: 2"}]}"#
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class LocalizedGuideCatalogue: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
        XCTAssertEqual(url.host, "api.miracleparade.com")
        XCTAssertEqual(url.path, "/v1/retrieve")
        XCTAssertEqual(Set(query.map(\.name)), ["q", "lang", "limit", "langs"])
        let body: String
        switch (value("lang"), value("q")) {
        case ("deu", "Lebensguide: Wie man angelt"):
            body = #"""
            {"chunks":[{"kind":"guide","title":"Lebensguide","path":"/guides/life-guide","text":"Übersicht."},
             {"kind":"guide","title":"Lebensguide: Wie man angelt","path":"/guides/life-guide","text":"Ein Absatz übers Angeln."},
             {"kind":"critter","title":"Beispielfisch","path":"/gallery/sample-fish","text":"Ein Katalogeintrag."}]}
            """#
        case ("deu", "Lebensguide: Wie man die Schnur einholt"):
            body = #"{"chunks":[{"kind":"guide","title":"Lebensguide: Wie man die Schnur einholt","path":"/guides/life-guide","text":"Bei Rot loslassen."}]}"#
        case ("deu", "Lebensguide: Wie man Insekten fängt"):
            body = #"{"chunks":[{"kind":"guide","title":"Lebensguide","path":"/guides/life-guide","text":"Übersicht."}]}"#
        case ("eng", "Life Guide: How do I catch insects?"):
            body = #"{"chunks":[{"kind":"guide","title":"Life Guide: How do I catch insects?","path":"/guides/life-guide","text":"An insect-catching passage."}]}"#
        case ("deu", "Nachbarn Geschenke"):
            body = #"{"chunks":[{"kind":"guide","title":"Geschenke für Nachbarn","path":"/guides/neighbor-gifts","text":"Ein Absatz über Geschenke."}]}"#
        case ("deu", "Luca-Baum"), ("eng", "How does the Luca Arbor work?"):
            body = #"{"chunks":[]}"#
        default:
            XCTFail("Unexpected public guide search: \(url)")
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class BriefCatalogueFailure: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    // One session per test, one request at a time. Track attempts by the public topic.
    private final class Attempts: @unchecked Sendable {
        private let lock = NSLock()
        private var counts: [String: Int] = [:]

        func count(_ topic: String) -> Int {
            lock.withLock { counts[topic, default: 0] }
        }

        func record(_ topic: String) -> Int {
            lock.withLock {
                counts[topic, default: 0] += 1
                return counts[topic, default: 0]
            }
        }
    }
    private static let attempts = Attempts()

    static func count(_ topic: String) -> Int { attempts.count(topic) }

    override func startLoading() {
        guard let url = request.url, let topic = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "q" })?.value else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let attempt = Self.attempts.record(topic)
        if topic == "slow" && attempt == 1 {
            client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
            return
        }
        let status: Int
        switch topic {
        case "busy" where attempt == 1: status = 429
        case "pause", "down": status = 503
        default: status = 200
        }
        let headers = topic == "pause" ? ["Retry-After": "30"] : [:]
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"chunks":[]}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class OfflineGuideTests: XCTestCase {
    func testCookingPotQuestionsLeadToTheFirstDayDinnerInEnglishAndGermanOffline() throws {
        let english = try XCTUnwrap(GameGuideSearch.bundledGuide(
            "How do I get a cooking pot?", language: .eng))
        XCTAssertEqual(english.title, "Unlock the Cooking Pot")
        XCTAssertTrue(english.text.contains("First-Day Dinner"))
        XCTAssertTrue(english.text.contains("two mushrooms"))
        XCTAssertTrue(english.text.contains("Talk to Mobai"))
        XCTAssertTrue(english.text.contains("do not need to buy the pot"))

        let german = try XCTUnwrap(GameGuideSearch.bundledGuide(
            "Wie bekomme ich einen Kochtopf?", language: .deu))
        XCTAssertEqual(german.title, "Kochtopf freischalten")
        XCTAssertTrue(german.text.contains("Gemeinsames Essen am ersten Tag"))
        XCTAssertTrue(german.text.contains("zwei Pilze"))
        XCTAssertTrue(german.text.contains("Sprich danach mit Mobai"))
        XCTAssertTrue(german.text.contains("nicht kaufen"))
        XCTAssertEqual(english.sourceURL?.absoluteString, german.sourceURL?.absoluteString)
    }

    func testRecipeQuestionDoesNotBecomeACookingPotUnlockQuestion() {
        XCTAssertNil(GameGuideSearch.bundledGuide("What recipe can I make with mushrooms?", language: .eng))
        XCTAssertNil(GameGuideSearch.bundledGuide("How do I unlock the Blender?", language: .eng))
        XCTAssertNil(GameGuideSearch.bundledGuide("Wie schalte ich den Ofen frei?", language: .deu))
    }

    func testMsafiriGuideAnswersPackingAndRewardCollectionQuestionsOffline() async throws {
        let german = try XCTUnwrap(GameGuideSearch.bundledGuide(
            "Wo hole ich die Belohnungen von Msafiris Expedition ab?", language: .deu))
        XCTAssertTrue(german.text.contains("Luftbriefkasten"), german.text)
        XCTAssertTrue(german.text.contains("16. Dezember 2026"), german.text)

        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "7", server: "fixture"))
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: PlayGoalJournal(), gradeReader: reader())
        let tools = try await session.catalogue()
        let packing = try await tools.perform("search_game_guides",
            argumentsJSON: #"{"query":"What should I pack for Msafiri’s expedition tonight?"}"#)
        XCTAssertTrue(packing.contains("ordinary foods"), packing)
        let rewards = try await tools.perform("search_game_guides",
            argumentsJSON: #"{"query":"Where do I collect the rewards from Msafiri's expedition?"}"#)
        XCTAssertTrue(rewards.contains("PuffPost Box"), rewards)
        XCTAssertTrue(rewards.contains("December 16, 2026"), rewards)
        await session.close()
    }

    func testTreeCardGuideIsBundledForEnglishAndGermanQuestions() throws {
        let english = try XCTUnwrap(GameGuideSearch.bundledGuide(
            "Which tree should I try for the Reading Room Flooring today?", language: .eng))
        XCTAssertEqual(english.title, "Find tree Inspo Cards")
        XCTAssertTrue(english.text.contains("Ginkgo: Lounge Chair, Locker Unit, Wall, Flooring"))
        XCTAssertTrue(english.text.contains("Taffeh · Art Studio"))
        XCTAssertTrue(english.text.contains("player observations, not confirmed drop rules"))

        let german = try XCTUnwrap(GameGuideSearch.bundledGuide(
            "Wo finde ich Ideenkarten fürs Atelier?", language: .deu))
        XCTAssertEqual(german.title, "Baum-Ideenkarten finden")
        XCTAssertTrue(german.text.contains("Ginkgo: Lounge Chair, Locker Unit, Wall, Flooring"))
        XCTAssertTrue(german.text.contains("Taffeh · Art Studio"))
        XCTAssertTrue(german.text.contains("Spielerbeobachtungen, keine bestätigten Drop-Regeln"))
        XCTAssertEqual(english.sourceURL?.absoluteString, german.sourceURL?.absoluteString)
    }

    func testTreeCardGuideToolReturnsItsBundledAnswerWithoutCallingTheCatalogue() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OfflineCatalogue.self]
        let reader = CatalogueReader(session: URLSession(configuration: configuration))
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), gradeReader: reader)
        let tools = try await session.catalogue()
        let answer = try await tools.perform("search_game_guides", argumentsJSON:
            #"{"query":"Which tree should I try for the Reading Room Flooring today?"}"#)
        XCTAssertTrue(answer.contains("Find tree Inspo Cards"))
        XCTAssertTrue(answer.contains("https://petitcatalog.com/crafting-recipes"))
        XCTAssertTrue(answer.contains("Ginkgo: Lounge Chair, Locker Unit, Wall, Flooring"))
        XCTAssertTrue(answer.contains("visitor drops for these cards"))
        let german = try await tools.perform("search_game_guides", argumentsJSON:
            #"{"query":"Wo finde ich Focus Flooring Ideenkarten fürs Atelier?"}"#)
        await session.close()
        XCTAssertTrue(german.contains("Baum-Ideenkarten finden"))
        XCTAssertTrue(german.contains("Die Kartennamen stehen auf Englisch"))
        XCTAssertTrue(german.contains("Baobab: Doodle Board, Paint Jar Set, Focus Wallpaper, Focus Flooring"))
        XCTAssertTrue(german.contains("https://gamewith.jp/petitplanet/588177"))
    }

    func testTodayReadsThePublicWindowsAndKeepsTheReturnDateLocal() async throws {
        let now = try XCTUnwrap(PlanetReading.instant("2026-12-29T12:00:00Z"))
        let twoWeeksAgo = try XCTUnwrap(PlanetReading.instant("2026-12-15T12:00:00Z"))
        let yesterday = try XCTUnwrap(PlanetReading.instant("2026-12-28T12:00:00Z"))
        let reader = CatalogueReader(sampleTables: [
            "datasets/events": Data(#"""
            {"sections":[{"rows":[
                {"id":"closed","name":{"eng":"Lantern Hunt"},"start":"2026-12-20","end":"2026-12-26"},
                {"id":"too-old","name":{"eng":"Seed Fair"},"start":"2026-12-10","end":"2026-12-13"},
                {"id":"timed-ended","name":{"eng":"Morning Race"},"start":"2026-12-28","end":"2026-12-29T06:00:00Z"},
                {"id":"closing","name":{"eng":"Orchard Post","deu":"Obstgartenpost"},"start":"2026-12-20","end":"2026-12-30"},
                {"id":"starting","name":{"eng":"Winter Parade","deu":"Winterumzug"},"start":"2026-12-29T18:00:00Z","end":"2027-01-01"}
            ]}]}
            """#.utf8),
            "neighbor": Data(#"""
            [{"id":"fern","slug":"fern","kind":"neighbor","name":{"eng":"Fern","deu":"Farn"},
              "birthday":{"value":{"month":12,"day":30}}}]
            """#.utf8),
            "datasets/calendar": Data(#"""
            {"seasons":[{"start":"2026-12-28T06:00:00","end":"2027-01-04T05:59:59","season":"winter"}],"market":[]}
            """#.utf8),
            "critter": Data(#"""
            [{"id":"critter.1","category":"fish","name":{"eng":"Silver fish","deu":"Silberfisch"},"spawn":[{"seasons":["winter"]}]},
             {"id":"critter.2","category":"fish","name":{"eng":"Everyday fish"},"spawn":[{"seasons":["winter"]},{}]}]
            """#.utf8)
        ])
        let brief = await TodayBrief.load(using: reader, language: .deu, at: now)
        let rows = brief.rows(copy: .tool)
        XCTAssertEqual(rows.map(\.id), ["closing", "starting", "birthday", "catch"])
        XCTAssertEqual(rows.first?.title, "Obstgartenpost")
        XCTAssertEqual(rows.first?.detail, "Ends 2026-12-30.")
        XCTAssertEqual(rows[1].detail, "Starts 2026-12-29T18:00:00Z.")
        XCTAssertTrue(rows[2].title.contains("Farn"))
        XCTAssertTrue(rows[3].title.contains("Silberfisch"))
        XCTAssertNil(brief.status(copy: .tool))
        XCTAssertEqual(rows.first?.line, "Obstgartenpost · Ends 2026-12-30.")
        XCTAssertEqual(rows.first?.lines, "Obstgartenpost\nEnds 2026-12-30.")

        let recap = brief.returning(since: twoWeeksAgo, copy: .tool)
        XCTAssertTrue(recap.first.title.contains("Obstgartenpost"))
        XCTAssertEqual(recap.ended.map(\.id), ["timed-ended", "closed"])
        XCTAssertEqual(recap.open.map(\.id), ["closing"])
        XCTAssertEqual(brief.returning(since: yesterday, copy: .tool).ended.map(\.id), ["timed-ended"])
        let calendar = try await reader.eventCalendar(starting: "2026-12-29", limit: 1)
        let focused = try await reader.eventCalendar(starting: "2026-12-29", limit: 1, focusedEventID: "closed")
        XCTAssertEqual(focused.events.map(\.id), ["closed"])
        XCTAssertEqual(focused.weekDeadlineCount, calendar.weekDeadlineCount)
    }

    func testThePlayersVisitCardReadsDatesAloudInEnglishToo() async throws {
        let time = ISO8601DateFormatter()
        let start = time.string(from: .now.addingTimeInterval(-86_400)), end = time.string(from: .now.addingTimeInterval(86_400))
        let reader = CatalogueReader(sampleTables: [
            "datasets/events": Data(#"{"sections":[{"rows":[{"id":"letter","name":{"eng":"Orchard Post"},"start":"\#(start)","end":"\#(end)"}]}]}"#.utf8),
            "neighbor": Data("[]".utf8), "critter": Data("[]".utf8),
            "datasets/calendar": Data(#"{"seasons":[],"market":[]}"#.utf8)
        ])
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(),
                                                        gradeReader: reader, displayAdviceCards: true)
        let reply = try await session.reply("plan_play_session")
        await session.close()
        let card = try XCTUnwrap(reply.displayCards.first)
        XCTAssertEqual(card.headline, "Orchard Post")
        XCTAssertFalse(card.plainText().contains(end), card.plainText())
        XCTAssertFalse(reply.displayText.contains(end), reply.displayText)
        // The assistant keeps the exact published time.
        XCTAssertTrue(reply.text.contains(end), reply.text)
    }

    func testTodayOfflineKeepsAnInGameFirstStepAndExplainsTheMissingConnection() async {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OfflineCatalogue.self]
        let reader = CatalogueReader(session: URLSession(configuration: configuration))
        let brief = await TodayBrief.load(using: reader, language: .eng)
        XCTAssertEqual(brief.rows(copy: .tool).map(\.id), ["event-center"])
        XCTAssertTrue(brief.status(copy: .tool)?.contains("You’re offline") == true)
        XCTAssertFalse(brief.returning(since: .now, copy: .tool).readEvents)
    }

    func testABeginnerQuestionFindsTheHowToChapterBeforeSingleFish() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HowToCatalogue.self]
        let reader = CatalogueReader(session: URLSession(configuration: config))
        let fishing = try await reader.searchGuides("fishing")
        XCTAssertEqual(fishing.map(\.title), ["Life Guide: How do I fish?", "Sample Fish"])
        XCTAssertEqual(fishing.map(\.isGuide), [true, false])
        XCTAssertEqual(fishing.map(\.sentences), ["1. Pick the rod. 2. note: wait for a bite.", "It says \"hello: you\"!"])
        let museum = try await reader.searchGuides("museum")
        XCTAssertEqual(museum.map(\.title), ["Sample Fish"])
        let bond = try await reader.searchGuides("bond")
        XCTAssertEqual(bond.map(\.title), ["Sample Bond guide"])
    }

    func testGermanGuideSearchSendsOnlyCuratedTermsAndPrefersTheExactChapter() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LocalizedGuideCatalogue.self]
        let reader = CatalogueReader(session: URLSession(configuration: config))
        let fishing = try XCTUnwrap(GameGuideSearch("Wie angle ich mit Rosalind, die mir 27 Birnen gab?", language: .deu))
        XCTAssertEqual(fishing, GameGuideSearch("ANGELN!", language: .deu))
        let chapters = try await reader.searchGuides(fishing)
        XCTAssertEqual(chapters.language, .deu)
        XCTAssertEqual(chapters.passages.map(\.title), ["Lebensguide: Wie man angelt", "Lebensguide: Wie man die Schnur einholt", "Lebensguide"])
        let gifts = try XCTUnwrap(GameGuideSearch("Welche Geschenke mögen meine Nachbarn?", language: .deu))
        let passages = try await reader.searchGuides(gifts)
        XCTAssertEqual(passages.language, .deu)
        XCTAssertEqual(passages.passages.map(\.title), ["Geschenke für Nachbarn"])
        XCTAssertNil(GameGuideSearch("Was hat Rosalind gestern gesagt? 27 Birnen", language: .deu))
        XCTAssertNil(GameGuideSearch("Rosalinds Angelika", language: .deu))
        for everyday in ["Bäume fällen", "Wo verkaufe ich Gemüse?", "neuer Nachbar", "Ich bin müde", "Codes", "Blumen kreuzen",
                         "Wie komme ich über den Fluss?", "tägliche Aufgaben", "Ich kann nicht mehr rennen"] {
            XCTAssertNotNil(GameGuideSearch(everyday, language: .deu), everyday)
        }
        // English adds everyday words to its ordinary search and has no topic list of its own to offer.
        XCTAssertEqual(GameGuideSearch("How do I chop trees?", language: .eng), GameGuideSearch("wood", language: .eng))
        // The source finds nothing for "museum" itself, so the word leads to the topic.
        XCTAssertEqual(GameGuideSearch("museum", language: .eng), GameGuideSearch("donate creatures", language: .eng))
        XCTAssertNil(GameGuideSearch("Rosalind", language: .eng))
        XCTAssertNil(GameGuideSearch.examples(for: .eng))
        let examples = try XCTUnwrap(GameGuideSearch.examples(for: .deu))
        XCTAssertFalse(examples.isEmpty)
        for example in examples {
            XCTAssertNotNil(GameGuideSearch(example, language: .deu), example)
        }
    }

    func testRebellaStoneGuideAnswersInEnglishAndGermanWithoutAServiceRead() async throws {
        let reader = CatalogueReader(session: URLSession(configuration: .ephemeral))
        let english = try XCTUnwrap(GameGuideSearch("Which stones can Rebella open today?", language: .eng))
        let englishResult = try await reader.searchGuides(english)
        XCTAssertEqual(englishResult.language, .eng)
        XCTAssertEqual(englishResult.passages.map(\.title), ["Which stones can Rebella open today?"])
        XCTAssertTrue(englishResult.passages[0].text.contains("choose three guessed stones"))
        XCTAssertTrue(englishResult.passages[0].text.contains("chance, not a daily guarantee"))
        XCTAssertNotNil(englishResult.passages[0].sourceURL)

        let german = try XCTUnwrap(GameGuideSearch("Welche Steine kann Rebella heute öffnen?", language: .deu))
        let germanResult = try await reader.searchGuides(german)
        XCTAssertEqual(germanResult.language, .deu)
        XCTAssertEqual(germanResult.passages.map(\.title), ["Welche Steine kann Rebella heute öffnen?"])
        XCTAssertTrue(germanResult.passages[0].text.contains("wähle anschließend drei davon"))
        XCTAssertTrue(germanResult.passages[0].text.contains("keine Garantie"))
    }

    func testMiningSpotGuideAnswersTheEnglishAndGermanPlayerQuestionsOffline() async throws {
        let reader = CatalogueReader(session: URLSession(configuration: .ephemeral))
        for (question, language, expected, title) in [
            ("Where can I track mining spots?", GameLanguage.eng, "Miscellaneous", "How do I find mining spots?"),
            ("How do I pin mining spots?", GameLanguage.eng, "Miscellaneous", "How do I find mining spots?"),
            ("Wie markiere ich Erzvorkommen?", GameLanguage.deu, "Reißzwecke", "Wie finde ich Erz- und Steinvorkommen?"),
            ("Wie finde ich Erzvorkommen?", GameLanguage.deu, "Reißzwecke", "Wie finde ich Erz- und Steinvorkommen?")
        ] {
            let search = try XCTUnwrap(GameGuideSearch(question, language: language), question)
            let result = try await reader.searchGuides(search)
            XCTAssertEqual(result.language, language)
            XCTAssertEqual(result.passages.map(\.title), [title])
            XCTAssertTrue(result.passages[0].text.contains(expected), result.passages[0].text)
            XCTAssertEqual(result.passages[0].sourceURL?.absoluteString,
                           "https://petitplanetplanet.com/guides/track-mining-ore/")
        }

        guard case .guide(let answer) = try XCTUnwrap(SproutSignpost("Wie finde ich Erzvorkommen?", language: .deu)) else {
            return XCTFail("Ask should route the mining question to its guide")
        }
        XCTAssertEqual(answer.title, "Erz- und Steinvorkommen finden")
    }

    func testNeighborOfferGuideAnswersBothDirectionsAndTheWalkAwayQuestionOffline() async throws {
        let reader = CatalogueReader(session: URLSession(configuration: .ephemeral))
        for (question, language, expected, title) in [
            ("A Neighbor wants to buy my fish. Can I ask for more?", GameLanguage.eng, "usual sale value", "Is a Neighbor’s offer worth taking?"),
            ("Can I haggle with a Neighbor who is selling furniture?", .eng, "shop price", "Is a Neighbor’s offer worth taking?"),
            ("Kann ich ein Angebot vom Nachbarn ablehnen?", .deu, "das Angebot ablehnen", "Lohnt sich ein Angebot von Nachbarn?")
        ] {
            let search = try XCTUnwrap(GameGuideSearch(question, language: language), question)
            let result = try await reader.searchGuides(search)
            let passage = try XCTUnwrap(result.passages.first, question)
            XCTAssertEqual(result.language, language)
            XCTAssertEqual(passage.title, title)
            XCTAssertTrue(passage.text.contains(expected), passage.text)
            XCTAssertEqual(passage.sourceURL?.absoluteString, "https://miracleparade.com/data/neighbor-services")
        }
        guard case .guide(let answer) = try XCTUnwrap(SproutSignpost("Kann ich ein Angebot vom Nachbarn ablehnen?", language: .deu)) else {
            return XCTFail("Ask should route a Neighbor offer question to its guide")
        }
        XCTAssertEqual(answer.title, "Ein Angebot von Nachbarn einschätzen")
    }

    func testHumanFriendGiftQuestionsUseTheBundledGuideInEnglishAndGerman() async throws {
        let reader = CatalogueReader(session: URLSession(configuration: .ephemeral))
        for (question, language, expected) in [
            ("Could a Friendship Surprise Box hold one specific piece of furniture?", GameLanguage.eng, "cannot choose its contents"),
            ("Why is my friend's Gift Table missing?", .eng, "For a Brand-New Planet Station"),
            ("Kann eine Freundschafts-Überraschungsbox ein bestimmtes Möbelstück enthalten?", .deu, "zufällig"),
            ("Warum fehlt der Geschenketisch meines Freundes?", .deu, "Für eine brandneue Planetenstation")
        ] {
            let search = try XCTUnwrap(GameGuideSearch(question, language: language), question)
            let result = try await reader.searchGuides(search)
            let passage = try XCTUnwrap(result.passages.first, question)
            XCTAssertEqual(result.language, language)
            XCTAssertEqual(passage.sourceURL?.absoluteString,
                           "https://gamenavi.net/petit-planet/guides/friendship-surprise-box/")
            XCTAssertTrue(passage.text.localizedCaseInsensitiveContains(expected), passage.text)
        }

        XCTAssertNil(GameGuideSearch.bundledGuide("What gift should I give this Neighbor?"))
    }

    func testMeteoriteAndTerraformingQuestionsUseTheBundledGuideOffline() async throws {
        let reader = CatalogueReader(session: URLSession(configuration: .ephemeral))
        for (question, language, expected) in [
            ("Should I sell Meteorite Ore?", GameLanguage.eng, "23"),
            ("How do I unlock Cliff Mode and Water Mode?", .eng, "Planet Landscaping Galore"),
            ("Soll ich Meteoritenerz verkaufen?", .deu, "23 Erz"),
            ("Wie schalte ich Cliff Mode und Water Mode frei?", .deu, "Planet Landscaping Galore")
        ] {
            let search = try XCTUnwrap(GameGuideSearch(question, language: language), question)
            let result = try await reader.searchGuides(search)
            XCTAssertEqual(result.language, language)
            let passage = try XCTUnwrap(result.passages.first, question)
            XCTAssertTrue(passage.text.contains(expected), passage.text)
            XCTAssertEqual(passage.bundledSources.count, 4)
            XCTAssertEqual(passage.sourceURL?.absoluteString,
                           "https://www.destructoid.com/how-to-get-meteorite-ore-in-petit-planet/")
        }
    }

    func testPublicPassageCannotChooseBundledSourceLinks() throws {
        let data = Data(#"{"title":"Sample","text":"Guide text","path":"/guides/sample","linkedSource":"https://example.org","bundledSources":[{"title":"Other","url":"https://example.org"}]}"#.utf8)
        let passage = try JSONDecoder().decode(CatalogueReader.GuidePassage.self, from: data)
        XCTAssertTrue(passage.bundledSources.isEmpty)
        XCTAssertEqual(passage.sourceURL?.absoluteString, "https://miracleparade.com/guides/sample")
        XCTAssertNil(GameGuideSearch.bundledGuide("What does Rebella love?"))
        XCTAssertNotNil(GameGuideSearch.bundledGuide("I have four unidentified stones. How many can I crack?"))
        XCTAssertNotNil(GameGuideSearch.bundledGuide("Where can I track mining spots?"))
    }

    func testGermanGuideSearchIdentifiesEnglishFallbackAndAllowsAnEmptyResponse() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LocalizedGuideCatalogue.self]
        let reader = CatalogueReader(session: URLSession(configuration: config))
        let insects = try XCTUnwrap(GameGuideSearch("Wie fange ich Insekten?", language: .deu))
        let fallback = try await reader.searchGuides(insects)
        XCTAssertEqual(fallback.language, .eng)
        XCTAssertEqual(fallback.passages.map(\.title), ["Life Guide: How do I catch insects?"])
        let arbor = try XCTUnwrap(GameGuideSearch("Wie funktioniert der Luca-Baum?", language: .deu))
        let empty = try await reader.searchGuides(arbor)
        XCTAssertTrue(empty.passages.isEmpty)
    }

    func testRetryOnceAndRespectTheServerPause() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [BriefCatalogueFailure.self]
        let reader = CatalogueReader(session: URLSession(configuration: config))
        for topic in ["slow", "busy"] {
            _ = try await reader.searchGuides(topic)
            XCTAssertEqual(BriefCatalogueFailure.count(topic), 2)
        }
        do {
            _ = try await reader.searchGuides("down")
            XCTFail("Expected failure after one retry")
        } catch CatalogueReader.Failure.unavailable {}
        XCTAssertEqual(BriefCatalogueFailure.count("down"), 2)
        for topic in ["pause", "next"] {
            do {
                _ = try await reader.searchGuides(topic)
                XCTFail("Expected a pause on this route")
            } catch CatalogueReader.Failure.rateLimited(let date) {
                XCTAssertNotNil(date)
            }
        }
        XCTAssertEqual(BriefCatalogueFailure.count("pause"), 1)
        XCTAssertEqual(BriefCatalogueFailure.count("next"), 0)
    }

    func testEarningsOfflineKeepTheSavedCounts() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "7", server: "fixture"))
        let journal = PlayGoalJournal()
        _ = try await journal.recordCrop(itemID: "123", name: "Plum", quantity: 3, in: scope)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, gradeReader: reader())
        let tools = try await session.catalogue()
        let answer = try await tools.perform("search_game_guides", argumentsJSON: #"{"query":"Dough"}"#)
        XCTAssertTrue(answer.contains("Plum [123] · 3 counted"), answer)
        XCTAssertTrue(answer.contains("Community guides unavailable"), answer)
        await session.close()
    }

    private func reader(policy: String = "public, max-age=60", includeIslets: Bool = true,
                        savedOnly: Bool = false) throws -> CatalogueReader {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OfflineCatalogue.self]
        let cache = URLCache(memoryCapacity: 1_000_000, diskCapacity: 0, directory: nil)
        config.urlCache = cache
        let headers = ["Cache-Control": policy, "Date": "Mon, 02 Mar 2026 10:00:00 GMT"]
        for (url, name) in [(DailyGuide.source, "sample-daily"), (SnowfallGuide.source, "sample-snowfall"),
                            (OmnidexRewards.source, "sample-omnidex")] {
            let file = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers))
            cache.storeCachedResponse(CachedURLResponse(response: response, data: try Data(contentsOf: file)),
                                      for: URLRequest(url: url))
        }
        let file = try XCTUnwrap(Bundle.module.url(forResource: "sample-outing", withExtension: "json", subdirectory: "Fixtures"))
        let outing = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        for (url, key) in [(CreatureGuide.creatureSource, "creatures"), (CreatureGuide.isletSource, "islets")] {
            if key == "islets" && !includeIslets { continue }
            var dated = headers
            if key == "islets" { dated["Date"] = "Tue, 03 Mar 2026 10:00:00 GMT" }
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: dated))
            let data = try JSONSerialization.data(withJSONObject: XCTUnwrap(outing[key]))
            cache.storeCachedResponse(CachedURLResponse(response: response, data: data), for: URLRequest(url: url))
        }
        return CatalogueReader(session: URLSession(configuration: config), savedOnly: savedOnly)
    }

    func testSavedOnlyCatalogueReadsDatedReferenceAndNeverStartsARequest() async throws {
        let reader = try reader(savedOnly: true)
        let guide = try await CreatureGuide.loadDirectory(using: reader)
        XCTAssertTrue(guide.offlineNotice?.contains("2026-03-02T10:00:00Z") == true)
        XCTAssertTrue(guide.creatures.contains { $0.title == "Blue fin" })

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [BriefCatalogueFailure.self]
        let empty = CatalogueReader(session: URLSession(configuration: config), savedOnly: true)
        do {
            _ = try await empty.searchGuides("saved-only-missing")
            XCTFail("An empty cache should refuse the lookup")
        } catch CatalogueReader.Failure.unavailable {}
        XCTAssertEqual(BriefCatalogueFailure.count("saved-only-missing"), 0)
    }

    func testOfflineSightingAndOutingKeepSeparateReferenceDates() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "7", server: "fixture"))
        let journal = PlayGoalJournal()
        try await journal.recordCollection("Blue fin", category: .creatures, state: .wanted, replacing: nil, in: scope)
        for routes in [true, false] {
            let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal,
                                                            gradeReader: reader(includeIslets: routes))
            let tools = try await session.catalogue()
            let hint = try await tools.perform("narrow_creature_sighting", argumentsJSON:
                #"{"habitat":"InlandRiver","shadow_size":"Small","planet_hour":12,"biome":"planetoid.hexia"}"#)
            let stamp = "Creatures · Saved reference from 2026-03-02T10:00:00Z"
            XCTAssertTrue(hint.contains(stamp), hint)
            XCTAssertFalse(hint.contains("Blue fin"))
            XCTAssertFalse(hint.contains("Islets ·"))
            let trip = try await tools.perform("plan_creature_outing", argumentsJSON:
                #"{"planet_hour":22,"season":"summer","weather":"rain"}"#)
            XCTAssertTrue(trip.contains(stamp), trip)
            XCTAssertTrue(trip.contains("Blue fin"), trip)
            XCTAssertEqual(trip.contains("Islets · Saved reference from 2026-03-03T10:00:00Z"), routes)
            XCTAssertEqual(trip.contains("Sample Bend"), routes)
            XCTAssertEqual(trip.contains("Islet routes unavailable"), !routes)
            XCTAssertFalse(trip.contains("No matching stops listed"))
            let inland = try await tools.perform("plan_creature_outing", argumentsJSON:
                #"{"planet_hour":12,"biome":"planetoid.hexia"}"#)
            XCTAssertTrue(inland.contains("Fits your report · Blue fin"), inland)
            XCTAssertFalse(inland.contains("Islet routes unavailable"))
            await session.close()
        }
    }

    func testAddGuideCountersToAHandwrittenListWithoutResettingCheckmarks() async throws {
        let guide = try await DailyGuide.load(using: reader())
        let start = Date(timeIntervalSince1970: 0)
        let typed = try DailyGuide.Checklist(adding: "Water the plum trees", on: .mingle, setNumber: nil, to: nil, at: start)
        let first = try XCTUnwrap(typed.entries.first)
        let checked = typed.changing(first.id, done: true)
        let selected = guide.search("Water the plum trees").map(\.id)
        let extended = checked.addingMissing(from: guide, openIDs: selected)
        let restored = try JSONDecoder().decode(DailyGuide.Checklist.self, from: JSONEncoder().encode(extended))
        XCTAssertEqual(restored.savedAt, start)
        XCTAssertEqual(restored.entries.count, 2)
        XCTAssertEqual(restored.completed, checked.completed)
        XCTAssertEqual(restored.entries.first, checked.entries.first)
        XCTAssertEqual(restored.addingMissing(from: guide, openIDs: selected), restored)
        XCTAssertTrue(restored.report.contains("Saved reference from 2026-03-02T10:00:00Z"))
        XCTAssertEqual(Snowfall.Footprints(restored.currentOpen())?.potential, 2)
        let added = try XCTUnwrap(restored.open.first?.tasks.first)
        XCTAssertEqual(added.board, .footprints)
        XCTAssertNotEqual(restored.taskID(for: added), restored.taskID(for: first))
        let removed = try XCTUnwrap(restored.removing(added.id))
        XCTAssertNil(removed.offlineNotice)
        let again = removed.addingMissing(from: guide, openIDs: selected)
        let fresh = try XCTUnwrap(again.open.first?.tasks.first)
        XCTAssertNotEqual(restored.taskID(for: added), again.taskID(for: fresh))

        let unspecified = try DailyGuide.Checklist(adding: "Garden day", on: .footprints, setNumber: nil, to: checked)
        XCTAssertEqual(unspecified.addingMissing(from: guide, openIDs: selected), unspecified)
        XCTAssertThrowsError(try DailyGuide.Checklist(adding: "garden day", on: .footprints, setNumber: 1, to: unspecified))
    }

    func testScreenshotReviewRechecksOnlyAnOlderExactCounter() async throws {
        let guide = try await DailyGuide.load(using: reader())
        let footprint = try XCTUnwrap(guide.search("Water the plum trees", on: .footprints).first)
        let mingle = try XCTUnwrap(guide.search("Water the plum trees", on: .mingle).first)
        let start = Date(timeIntervalSince1970: 0)
        let today = start.addingTimeInterval(86400 * 10)
        let saved = DailyGuide.Checklist(guide: guide, openIDs: [footprint.id, mingle.id], at: start)
            .changing(footprint.id, done: true, at: start)
        let next = saved.addingMissing(from: guide, openIDs: [footprint.id], confirmingOlderMatches: true, at: today)
        XCTAssertEqual(next.savedAt, start)
        XCTAssertEqual(next.currentOpen(at: today).flatMap(\.tasks).map(\.id), [footprint.id])
        XCTAssertEqual(next.entries.filter { next.needsRecheck($0, at: today) }.map(\.id), [mingle.id])
        let progress = next.changing(footprint.id, done: true, at: today).boardProgress(at: today)
        XCTAssertEqual(progress.map(\.board), [.footprints, .mingle])
        XCTAssertEqual(progress.map(\.recordedToday), [1, 0])
        XCTAssertEqual(progress.map(\.checkedToday), [1, 0])
        XCTAssertEqual(progress.map(\.toRecheck), [0, 1])
        XCTAssertEqual(next.addingMissing(from: guide, openIDs: [footprint.id], confirmingOlderMatches: true, at: today), next)
        let ambiguous = try DailyGuide.Checklist(adding: footprint.title, on: footprint.board, setNumber: nil, to: nil, at: start)
        XCTAssertEqual(ambiguous.addingMissing(from: guide, openIDs: [footprint.id], confirmingOlderMatches: true, at: today), ambiguous)
    }

    func testDatedPublicTablesReachLocalToolsAndTheSavedChecklist() async throws {
        let reader = try reader()
        let table = try await DailyGuide.load(using: reader)
        let entry = try XCTUnwrap(table.entries.first)
        let list = DailyGuide.Checklist(guide: table, openIDs: [entry.id])
        let restored = try JSONDecoder().decode(DailyGuide.Checklist.self, from: JSONEncoder().encode(list))
        let date = "Saved reference from 2026-03-02T10:00:00Z"
        XCTAssertTrue(restored.report.contains(date))
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), gradeReader: reader)
        let tools = try await session.catalogue()
        let matches = try await tools.perform("search_daily_tasks", argumentsJSON: #"{"query":"plum"}"#)
        XCTAssertTrue(matches.contains("Garden day"))
        XCTAssertTrue(matches.contains(date))
        let rewards = try await tools.perform("plan_omnidex_rewards", argumentsJSON: #"{"subgroup_counts":{"flowers":5}}"#)
        XCTAssertTrue(rewards.contains("Check Flowers"))
        XCTAssertTrue(rewards.contains(date))
        let keepsake = try await tools.perform("plan_snowfall_keepsake", argumentsJSON:
            #"{"neighbor":"Heyu","reward":"sail","open":[{"board":"footprints","title":"Water the plum trees"}]}"#)
        XCTAssertTrue(keepsake.contains("Snowfall Keepsakes · " + date))
        XCTAssertTrue(keepsake.contains("Daily tasks · " + date))
        await session.close()
    }

    func testPlaySessionPutsTheClosestRewardFirstOnlyWhenAsked() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "7", server: "fixture"))
        let journal = PlayGoalJournal()
        try await journal.save(PlayGoal(title: "Long walk", minutes: 30), in: scope)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, gradeReader: reader())
        let tools = try await session.catalogue()
        let move = "Closest Omnidex reward first · Open Flowers in your Omnidex and look for an undiscovered entry."

        let plain = try await tools.perform("plan_play_session", argumentsJSON: "{}")
        XCTAssertFalse(plain.contains("Closest Omnidex reward first"), plain)
        let counted = try await tools.perform("plan_play_session", argumentsJSON: #"{"subgroup_counts":{"flowers":5}}"#)
        XCTAssertTrue(counted.contains(move), counted)
        XCTAssertTrue(counted.contains("Your closest known reward takes 1 new discovery in Flowers."), counted)
        XCTAssertTrue(counted.hasPrefix(move), counted)
        let unknown = try await tools.perform("plan_play_session", argumentsJSON: #"{"prioritize_reward":true}"#)
        XCTAssertTrue(unknown.contains("Reward priority · For reward advice, supply a discovery count or save a Planet Card for this planet."), unknown)

        _ = try await tools.perform("update_play_preferences", argumentsJSON: #"{"prioritize_reward":true}"#)
        let preferences = try await tools.perform("get_play_preferences", argumentsJSON: "{}")
        XCTAssertTrue(preferences.contains("Closest Omnidex reward first: on · saved"), preferences)
        let saved = try await tools.perform("plan_play_session", argumentsJSON: "{}")
        XCTAssertTrue(saved.contains("Reward priority · "), saved)
        let skipped = try await tools.perform("plan_play_session", argumentsJSON: #"{"prioritize_reward":false}"#)
        XCTAssertFalse(skipped.contains("Reward priority"), skipped)
        do {
            _ = try await tools.perform("plan_play_session", argumentsJSON: #"{"prioritize_reward":false,"subgroup_counts":{"flowers":5}}"#)
            XCTFail("Counts imply reward advice")
        } catch {
            XCTAssertTrue(String(describing: error).contains("Omit subgroup_counts when skipping reward advice"), String(describing: error))
        }
        let typed = try await session.reply("plan_play_session", prioritizeReward: false)
        XCTAssertFalse(typed.text.contains("Reward priority"), typed.text)
        await session.close()
    }

    func testUnverifiedDirectoryKeepsTheObservationWithoutSuggestingMatches() async throws {
        let session = try await LocalPlanetSession.openGuides(gradeReader: reader(policy: "no-store"))
        let tools = try await session.catalogue()
        let reply = try await tools.reply("narrow_creature_sighting", argumentsJSON:
            #"{"habitat":"InlandRiver","shadow_size":"Small","planet_hour":0,"reveal_names":true}"#)
        let observation = try XCTUnwrap(reply.sighting)
        XCTAssertEqual(observation.clues, "Inland river · Small shadow · 0:00")
        XCTAssertTrue(reply.text.contains(observation.clues))
        XCTAssertTrue(reply.text.contains("Couldn’t check possible matches"), reply.text)
        XCTAssertFalse(reply.text.contains("No listed possibilities"))
        XCTAssertFalse(reply.text.contains("Blue fin"))
        let journal = PlayGoalJournal()
        let plan = try await journal.save(observation.goal(), in: .personal)
        XCTAssertEqual(plan.latestOpenBookmark?.sighting, observation)
        XCTAssertTrue(plan.collectionNotes.isEmpty)
        await session.close()
    }

    func testTableRequiringRevalidationRemainsUnavailableOffline() async throws {
        let reader = try reader(policy: "public, max-age=0, must-revalidate")
        do {
            _ = try await CreatureGuide.loadDirectory(using: reader)
            XCTFail("Could not verify creature clues while offline.")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .notConnectedToInternet)
        }
        do {
            _ = try await DailyGuide.load(using: reader)
            XCTFail("Could not verify this table while offline.")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .notConnectedToInternet)
        }
    }

    func testExampleTasksFollowTheGameLanguageAndCanBeFoundInIt() async throws {
        let file = try XCTUnwrap(Bundle.module.url(forResource: "sample-daily", withExtension: "json", subdirectory: "Fixtures"))
        let reader = CatalogueReader(sampleTables: ["datasets/daily-tasks": try Data(contentsOf: file)])
        let german = try await DailyGuide.load(using: reader, language: "deu")
        let english = try await DailyGuide.load(using: reader)

        let watering = try XCTUnwrap(german.search("gießen", on: .mingle).first)
        XCTAssertEqual(german.playerTitle(watering, gameLanguage: .deu), "Pflaumenbäume gießen")
        XCTAssertEqual(german.search("Water the plum trees").map(\.id), german.search("Pflaumenbäume gießen").map(\.id))
        XCTAssertTrue(english.search("gießen").isEmpty)

        let gathering = try XCTUnwrap(german.search("Pflaumen pflücken").first)
        XCTAssertEqual(german.playerNote(gathering), "Such dir eine Aufgabe im Obstgarten aus")
        XCTAssertEqual(english.playerNote(gathering), "Choose one orchard task")
        // Saved checklists keep the English key, so a change of language never loses a task.
        XCTAssertEqual(german.entries.map(\.title), english.entries.map(\.title))
    }
}
