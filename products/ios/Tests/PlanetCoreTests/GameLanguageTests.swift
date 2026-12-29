import Foundation
@testable import PlanetCore
import XCTest

final class GameLanguageTests: XCTestCase {
    func testAdviceSubstitutesPlayerTextOnceAndKeepsEnglishToolCopy() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".bundle")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let info = ["CFBundleIdentifier": "test.AdviceLanguage", "CFBundlePackageType": "BNDL",
                    "CFBundleDevelopmentRegion": "en"]
        let manifest = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try manifest.write(to: directory.appendingPathComponent("Info.plist"))
        let key = "%@ costs %@ Dough"
        let strings = [key: "%2$@ Moneten für %1$@"]
        let data = try PropertyListSerialization.data(fromPropertyList: strings, format: .xml, options: 0)
        try data.write(to: directory.appendingPathComponent("Localizable.strings"))
        let bundle = try XCTUnwrap(Bundle(path: directory.path))
        let name = "Teich %@ und 100%"
        XCTAssertEqual(AdviceLanguage.player.message(key, [name, 0], in: bundle), "0 Moneten für " + name)
        XCTAssertEqual(AdviceLanguage.tool.message(key, [name, 0], in: bundle), name + " costs 0 Dough")
    }

    func testPlayerCropLabelsComeFromThePublicCatalogueIndex() throws {
        let catalogue = try names()
        XCTAssertEqual(catalogue.playerCropLabel("Moonberry"), "Mondbeere")
        XCTAssertNotEqual(catalogue.playerCropLabel("Pear"), "Pear")
        XCTAssertTrue(catalogue.playerCropLabel("Pear").hasPrefix("Pear ("))
    }

    func testFirstSupportedDeviceLanguageAndChineseScript() {
        XCTAssertEqual(GameLanguage.preferred(["nl-NL", "de-AT"]), .deu)
        XCTAssertEqual(GameLanguage.preferred(["zh-Hant-CN"]), .cht)
        XCTAssertEqual(GameLanguage.preferred(["zh-Hans-HK"]), .chs)
        XCTAssertEqual(GameLanguage.preferred(["zh_TW"]), .cht)
        XCTAssertEqual(GameLanguage.preferred(["zh-SG"]), .chs)
        XCTAssertEqual(GameLanguage.preferred(["pl"]), .eng)
        XCTAssertEqual(Set(CatalogueReader.languageCodes).count, 14)
    }

    func testSampleNamesTranslateOnlyFictionalNamesAndMatchBothSpellings() {
        XCTAssertEqual(SampleNames.display("Orchard Friend", language: .deu), "Freundin vom Obstgarten")
        XCTAssertEqual(SampleNames.display("Wheat", language: .deu), "Weizen")
        XCTAssertEqual(SampleNames.display("Potato", language: .deu), "Potato")
        XCTAssertEqual(SampleNames.display("Orchard Friend", language: .eng), "Orchard Friend")
        XCTAssertTrue(SampleNames.matches("Obstgarten", english: "Orchard Friend", language: .deu))
        XCTAssertTrue(SampleNames.matches("Orchard", english: "Orchard Friend", language: .deu))
        XCTAssertFalse(SampleNames.matches("", english: "Orchard Friend", language: .deu))
        // Every page asks the shared names, and a name of our own making carries no doubt about its translation.
        let german = GameNames(language: .deu)
        XCTAssertEqual(german.playerName("recipe.900001", fallback: "Sample Garden Loaf"), "Gartenlaib")
        XCTAssertEqual(german.name("sample.1", fallback: "Plum Lantern"), "Pflaumenlaterne")
        XCTAssertEqual(german.neighbor(named: "Cove Friend"), "Freund aus der Bucht")
        XCTAssertEqual(GameNames().playerName("recipe.900001", fallback: "Sample Garden Loaf"), "Sample Garden Loaf")
    }

    private func names() throws -> GameNames {
        let rows = try JSONDecoder().decode([IndexName].self, from: Data(#"""
        [{"id":"crop.1","name":"Mondbeere"},{"id":"recipe.2","name":"Mondkuchen"},
         {"id":"crop.3","name":" "},{"id":"forage.3","name":"Blatt"},
         {"id":"critter.4","name":"Glühfisch"}]
        """#.utf8))
        let english = try JSONDecoder().decode([IndexName].self, from: Data(#"""
        [{"id":"crop.1","name":"Moonberry"},{"id":"recipe.2","name":"Moon cake"},
         {"id":"crop.3","name":"Pear"},{"id":"forage.3","name":"Leaf"},
         {"id":"critter.4","name":"Glowfish"}]
        """#.utf8))
        return GameNames(language: .deu, rows: zip(rows, english).map { (row: $0.0, english: Optional($0.1)) })
    }

    func testDonationReportFollowsTheGameLanguageAndIsFoundByEitherName() throws {
        let saved = try JSONDecoder().decode(MuseumDonation.self, from: Data(#"""
        {"uid":"7","server":"fixture","creature_id":"critter.4","name":"Glowfish","mark":"donated",
         "source":"player_report","observed_at":"2026-12-20T10:00:00Z"}
        """#.utf8))
        let names = try names()
        XCTAssertEqual(saved.title(names: names), "Glühfisch")
        for query in ["", " glüh", "Glowfish", "critter.4"] {
            XCTAssertTrue(saved.matches(query, names: names), query)
        }
        XCTAssertFalse(saved.matches("Mondbeere", names: names))
        // Names that haven't loaded yet must not hide the report.
        XCTAssertTrue(saved.matches("glow", names: .init()))
    }

    func testPlayersReadTheServerNameInsteadOfTheRegionCode() {
        let titles = ["os_usa", "os_euro", "os_asia", "os_cht", "fixture"].map {
            PlanetReading.Role(uid: "7", server: $0).serverTitle
        }
        XCTAssertEqual(titles, ["America", "Europe", "Asia", "TW, HK, MO", "fixture"])
    }

    func testAnApplianceReportCountsInEveryGameLanguage() throws {
        let report = try JSONDecoder().decode(CookingReport.self, from: Data(#"""
        {"report_id":"kitchen","source":"player_report","observed_at":"2026-03-01T10:00:00Z","cookware":["Kochtopf"],"locked_cookware":["Oven","Blender"]}
        """#.utf8))
        let readings = CookingReadings([report])
        for language in GameLanguage.allCases {
            let names = MemoGuide.Appliance.allCases.map { $0.name(in: language) }
            XCTAssertEqual(names.map { CookingReadings.cookwareCheck(for: $0, in: readings.cookware) != nil },
                           MemoGuide.Appliance.allCases.map { $0 != .pot }, language.rawValue)
        }
        XCTAssertNotNil(CookingReadings.cookwareCheck(for: #"Máy Ép\nTrái Cây"#, in: readings.cookware))
        XCTAssertNil(MemoGuide.applianceMemo(for: "Kochtopf", language: "deu"))
    }

    func testApplianceQuestionsInEveryGameLanguage() {
        let questions: [GameLanguage: String] = [
            .eng: "What does the Mixer Memo need?", .deu: "Wo ist der Entsafter?", .fra: "Le Mixeur",
            .spa: "La Licuadora", .por: "Liquidificador", .ita: "Il Frullatore", .rus: "Блендер",
            .tur: "Blender", .vie: "Máy Ép Trái Cây", .tha: "หาเครื่องคั้นน้ำผลไม้ได้ที่ไหน",
            .jpn: "ミキサーの入手方法", .kor: "착즙기는 어디에?", .chs: "榨汁机怎么获得", .cht: "榨汁機怎麼獲得"
        ]
        for language in GameLanguage.allCases {
            for query in [questions[language] ?? "", "Mixer"] {
                let clues = MemoGuide.applianceClues(in: query, language: language)
                XCTAssertEqual(clues.count, 1, language.rawValue)
                XCTAssertTrue(clues.first?.contains("More New Kitchen Appliances") == true, language.rawValue)
            }
        }
        XCTAssertTrue(MemoGuide.applianceClues(in: "four potatoes", language: .eng).isEmpty)
        XCTAssertTrue(MemoGuide.applianceClues(in: "Ofenkartoffel", language: .deu).isEmpty)
        XCTAssertTrue(MemoGuide.applianceClues(in: "オーブン", language: .eng).isEmpty)
        XCTAssertEqual(MemoGuide.applianceMemo(for: "Four", language: "fra"), "Try Out New Kitchen Appliances")
    }

    func testNamesFollowIDsAndPreservePersonalLabels() throws {
        let names = try names()
        let stack = BagCrop(itemID: "crop.1", name: "Moonberry", quantity: 3, observedAt: .now)
        XCTAssertEqual(names.stack(stack), "Mondbeere")
        XCTAssertEqual(stack.name, "Moonberry")
        XCTAssertEqual(names.name("crop.3", fallback: "Other"), "Pear")
        XCTAssertEqual(names.market("3", fallback: "Unknown"), "Unknown")
        let personal = BagCrop(itemID: "personal.1", name: "Moonberry", quantity: 1, observedAt: .now)
        XCTAssertEqual(names.stack(personal), "Moonberry")
        let note = CollectionNote(category: .creatures, name: "Glowfish", state: .wanted,
                                  note: "Meet me by Moonberry Hill", reportedAt: .now, portableEntryID: "critter.4")
        XCTAssertEqual(names.note(note), "Glühfisch")
        XCTAssertEqual(CollectionSearch(query: "Glühfisch").matches(in: [note], names: names), [note])
        XCTAssertEqual(CollectionSearch(query: "Glowfish").matches(in: [note], names: names), [note])
        XCTAssertEqual(note.note, "Meet me by Moonberry Hill")
        XCTAssertTrue(note.description(names: names).hasPrefix("Glühfisch"))
        XCTAssertTrue(note.wantedAdvice(names: names).contains("Meet me by Moonberry Hill"))
        let shop = HomeShopReading(observedAt: .now, endsAt: nil, bids: [.init(itemID: "1", name: "Moonberry", unitPrice: 3)])
        XCTAssertTrue(shop.report(names: names).contains("Mondbeere"))
        XCTAssertTrue(shop.report().contains("Moonberry"))
    }

    func testPlayerMarketMarksAnUnconfirmedGameNameWithoutChangingTheSourceName() throws {
        let current = try names()
        XCTAssertEqual(current.playerMarket("1", fallback: "Moonberry"), "Mondbeere")
        XCTAssertEqual(current.market("99", fallback: "Pear"), "Pear")
        XCTAssertNotEqual(current.playerMarket("99", fallback: "Pear"), "Pear")

        let oldIndex = Data(#"""
        {"language":"deu","entries":{"crop.1":{"display":"Moonberry"}},
         "slugs":{},"marketIDs":{"1":"crop.1"},"neighbors":{}}
        """#.utf8)
        let restored = try JSONDecoder().decode(GameNames.self, from: oldIndex)
        XCTAssertEqual(restored.market("1", fallback: "Pear"), "Moonberry")
        let shown = restored.playerMarket("1", fallback: "Pear")
        XCTAssertTrue(shown.contains("Moonberry"))
        XCTAssertNotEqual(shown, "Moonberry")
    }

    func testPlayerCropLabelsKeepGradesDistinctAndUseIDsForUnnamedItems() throws {
        let rows = try JSONDecoder().decode([IndexName].self, from: Data(#"""
        [{"id":"forage.30214","name":"Verkümmerter Weizen"},
         {"id":"forage.30215","name":"Weizen"},
         {"id":"forage.30217","name":"Üppiger Weizen"}]
        """#.utf8))
        let names = GameNames(language: .deu, rows: rows.map { (row: $0, english: nil) })
        let bids = ["30214", "30215", "30217"].map {
            HomeShopReading.Bid(itemID: $0, name: "Wheat", unitPrice: 3)
        }
        XCTAssertEqual(bids.map(names.playerBid), ["Verkümmerter Weizen", "Weizen", "Üppiger Weizen"])
        let watch = PriceWatch(itemID: "30215", name: "Item 30215", minimum: 20)
        XCTAssertTrue(names.playerWatch(watch).contains("Weizen"))
        XCTAssertFalse(names.playerWatch(watch).contains(watch.itemID))
        XCTAssertTrue(names.watch(watch).contains("[30215]"))

        let first = names.playerMarket("99901", fallback: "Item 99901")
        let second = names.playerMarket("99902", fallback: nil)
        XCTAssertTrue(first.contains("(99901)"))
        XCTAssertTrue(second.contains("(99902)"))
        XCTAssertNotEqual(first, second)
    }

    func testResidentListsUseCatalogueNamesAndKeepUnknownSpellings() throws {
        let german = try JSONDecoder().decode([IndexName].self, from: Data(#"[{"id":"neighbor.1","slug":"moss","kind":"neighbor","name":"Moos"}]"#.utf8))
        let english = try JSONDecoder().decode([IndexName].self, from: Data(#"[{"id":"neighbor.1","slug":"moss","kind":"neighbor","name":"Moss"}]"#.utf8))
        let names = GameNames(language: .deu, rows: zip(german, english).map { (row: $0.0, english: Optional($0.1)) })
        XCTAssertEqual(names.neighbor(named: "Moss"), "Moos")
        XCTAssertEqual(names.neighbor(named: "Moos"), "Moos")
        XCTAssertEqual(names.neighbor(named: "Someone new"), "Someone new")
    }

    func testCropsStandInTheOrderOfTheNamesOnScreen() throws {
        var table = try JSONDecoder().decode(CropTable.self, from: Data(#"""
            {"sections":[{"id":"crops","rows":[
              {"crop":{"eng":"Blueberry","deu":"Heidelbeere"},"stages":4},{"crop":{"eng":"Potato","deu":"Kartoffel"},"stages":2},
              {"crop":{"eng":"Eggplant","deu":"Aubergine"}}]}]}
            """#.utf8))
        XCTAssertEqual(table.namesAsShown, ["Blueberry", "Eggplant", "Potato"])
        table.language = "deu"
        XCTAssertEqual(table.namesAsShown, ["Eggplant", "Blueberry", "Potato"])
        XCTAssertEqual(table.growthStages(of: "Potato"), 2)
        XCTAssertNil(table.growthStages(of: "Eggplant"))
    }

    func testSuggestedSeedAmountsUseTheChosenLanguage() throws {
        var table = try JSONDecoder().decode(CropTable.self, from: Data(#"""
        {"sections":[{"id":"crops","rows":[
          {"crop":{"eng":"Wheat","deu":"Weizen"},"seed_price":2,"limit":9}]}]}
        """#.utf8))
        table.language = "deu"
        let estimate = table.seedEstimate(["Wheat": 5], availableDough: 6)
        XCTAssertEqual(estimate.options.map(\.crop), ["Wheat"])
        XCTAssertTrue(estimate.options[0].label.hasPrefix("Keep 3 × Weizen"), estimate.options[0].label)
    }

    func testLaterMatchKeepsThePlayersOwnIdentity() async throws {
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "42", server: "fixture"))
        let own = CollectionNote(category: .creatures, name: "Blue one", state: .wanted, note: "", reportedAt: .now,
                                 portableEntryID: "local.7")
        XCTAssertNil(own.linkedID)
        let link = CollectionNote.link(own, to: "critter.4")
        XCTAssertEqual(link.portable, "local.7")
        XCTAssertEqual(link.matched, "critter.4")
        let saved = try await journal.recordCollection("Glowfish", category: .creatures, state: .wanted,
                                                       replacing: nil, in: scope, catalogueID: "critter.4")
        XCTAssertNil(saved.matchedID)
        XCTAssertEqual(saved.linkedID, "critter.4")
    }

    func testWidgetAndGoalSearchUseTheSameNamesWithoutChangingThePlan() async throws {
        let names = try names()
        let card = try JSONDecoder().decode(RecipeGuide.Recipe.self, from: Data(#"""
        {"id":"recipe.2","slug":"moon-cake","name":{"eng":"Moon cake"},
         "materials":[{"qty":1,"item":{"id":"crop.1","name":{"eng":"Moonberry"}}}]}
        """#.utf8))
        let recipe = SavedRecipe(card)
        var goal = PlayGoal(title: recipe.defaultGoalTitle, minutes: 5)
        goal.recipe = recipe
        let journal = PlayGoalJournal()
        let plan = try await journal.save(goal, in: .personal)
        XCTAssertEqual(plan.findGoals("Mondbeere", names: names).first?.id, goal.id)
        XCTAssertEqual(plan.findGoals("Moonberry", names: names).first?.id, goal.id)
        XCTAssertEqual(plan.findGoals("Mondkuchen", names: names).first?.id, goal.id)
        let widget = plan.homeScreenPlan(named: nil, server: nil, names: names)
        XCTAssertEqual(widget.steps.first?.title, "Craft Mondkuchen")
        XCTAssertTrue(plan.packingStep(for: goal.id, names: names)?.contains("Mondbeere") == true)
        XCTAssertTrue(plan.agenda(availableMinutes: 1).firstChoiceNotice(goal.id, names: names)?.contains("Mondkuchen") == true)
        XCTAssertEqual(plan.goals.first?.title, "Craft Moon cake")
        let updated = try await journal.change(.save, title: "Craft Mondkuchen", id: goal.id,
                                               minutes: 8, in: .personal, names: names)
        XCTAssertEqual(updated.title, "Craft Moon cake")
        XCTAssertEqual(updated.minutes, 8)
        goal.title = "My Moon cake experiment"
        XCTAssertEqual(names.goal(goal), goal.title)
    }

    func testChangingLanguageDoesNotCreateAnotherCreatureReport() async throws {
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "42", server: "fixture"))
        let wanted = try await journal.recordCollection("Glowfish", category: .creatures, state: .wanted,
                                                        note: "After dark", replacing: nil, in: scope, catalogueID: "critter.4")
        let found = try await journal.recordCollection(wanted.name, category: .creatures, state: .discovered,
                                                       replacing: wanted, in: scope, catalogueID: "critter.4")
        let plan = try await journal.read(scope)
        XCTAssertEqual(plan.collectionNotes, [found])
        XCTAssertEqual(found.note, "After dark")
        XCTAssertEqual(found.portableEntryID, "critter.4")
    }

    func testPublishedTimesReadNaturallyAndKeepTheServersClock() {
        let german = Locale(identifier: "de_DE"), english = Locale(identifier: "en_US")
        let home = PlayerLanguage.publishedTime("2026-12-27T06:00:00", locale: german)
        XCTAssertTrue(home.hasPrefix("27. Dez. 2026") && home.hasSuffix("06:00"), home)
        let american = PlayerLanguage.publishedTime("2027-01-03 05:59:59", locale: english)
        XCTAssertTrue(american.contains("Jan 3, 2027") && american.contains("5:59"), american)
        XCTAssertEqual(PlayerLanguage.publishedTime("2026-12-28", locale: english), "Dec 28, 2026")
        let nearby = PlayerLanguage.publishedTime("2026-12-27T06:00:00", showsYear: false, locale: german)
        XCTAssertTrue(nearby.hasPrefix("27. Dez.") && nearby.hasSuffix("06:00") && !nearby.contains("2026"), nearby)
        let zoned = PlayerLanguage.publishedTime("2026-11-30T23:59:00+08:00", locale: german)
        XCTAssertTrue(zoned.hasPrefix("30. Nov. 2026") && zoned.hasSuffix("23:59 (UTC+8)"), zoned)
        XCTAssertTrue(PlayerLanguage.publishedTime("2026-11-30T23:59:00Z", locale: german).hasSuffix("23:59 (UTC)"))
        for untouched in ["To be announced", "2026-02-30", ""] {
            XCTAssertEqual(PlayerLanguage.publishedTime(untouched, locale: german), untouched)
        }
    }

    func testAPublishedTimeWithAZoneAlsoReadsOnThePlayersOwnClock() throws {
        let german = Locale(identifier: "de_DE")
        let berlin = try XCTUnwrap(TimeZone(identifier: "Europe/Berlin")), shanghai = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let own = try XCTUnwrap(PlayerLanguage.ownClock("2027-01-03T05:59:59+08:00", timeZone: berlin, locale: german))
        XCTAssertTrue(own.hasPrefix("2. Jan.") && own.hasSuffix("22:59"), own)
        XCTAssertNil(PlayerLanguage.ownClock("2027-01-03T05:59:59+08:00", timeZone: shanghai, locale: german))
        // Without a zone the publisher's clock is unknown, so no moment is claimed.
        for unzoned in ["2027-01-03T05:59:59", "2027-01-03", "2027-02-22", "To be announced"] {
            XCTAssertNil(PlayerLanguage.ownClock(unzoned, timeZone: berlin, locale: german), unzoned)
        }
    }

    func testGuidePagesOpenInTheGameLanguage() throws {
        func opened(_ address: String, in language: GameLanguage) throws -> String {
            language.page(for: try XCTUnwrap(URL(string: address))).absoluteString
        }
        let site = "https://miracleparade.com"
        XCTAssertEqual(try opened(site + "/guides/life-guide", in: .deu), site + "/deu/guides/life-guide")
        XCTAssertEqual(try opened(site + "/gallery?class=fish#rare", in: .cht), site + "/cht/gallery?class=fish#rare")
        XCTAssertEqual(try opened(site, in: .deu), site + "/deu")
        XCTAssertEqual(try opened(site + "/", in: .deu), site + "/deu")
        for untouched in [site + "/deu/calendar", site + "/fra/calendar", "https://api.miracleparade.com/v1/recipe",
                          "https://github.com/Wolfsblvt/petit-mcp", "mailto:hello@example.com"] {
            XCTAssertEqual(try opened(untouched, in: .deu), untouched)
        }
        XCTAssertEqual(try opened(site + "/calendar", in: .eng), site + "/calendar")
    }
}
