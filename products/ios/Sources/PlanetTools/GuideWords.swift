import PlanetCore

/// Words the phone may send to the public guide search. Everything else in a question stays on this device,
/// so keep names, amounts and anything about one player out of these lists.
extension CatalogueReader {
    /// Convert a locally entered question into a query drawn from the published gameplay vocabulary.
    public static func publicGuideTopic(_ query: String) -> String? {
        if asksToEarn(query) { return "how to earn Dough" }
        let words = query.lowercased().split { !$0.isLetter }.map(String.init)
        guard words.contains(where: guideTopics.contains) else { return nil }
        return words.filter { guideTopics.contains($0) || joiningWords.contains($0) }.joined(separator: " ")
    }

    static func asksToEarn(_ query: String) -> Bool {
        let text = query.lowercased()
        let words = Set(text.split { !$0.isLetter }.map(String.init))
        let namesMoney = text.contains("money") || languageCodes.contains { code in
            let currency = GameMoney.name("Dough", language: code).lowercased()
            // Scripts without upper and lower case may write words together. "Xu" must not match inside "luxury".
            guard currency.first?.isCased == true else { return text.contains(currency) }
            return words.contains { $0.hasPrefix(currency) }
        }
        guard namesMoney else { return false }
        // What something costs is an ordinary guide question.
        return words.isDisjoint(with: ["cost", "costs", "price", "need", "pay", "spend", "unlock", "upgrade"])
    }

    /// A question needs at least one of these.
    private static let guideTopics = Set("""
        achievement achievements activities activity animal animals appliance appliances arbor autumn axe backpack bag
        bait banquet banquets beach bee bees begin beginner beginners birds birthday birthdays blender blueprint
        blueprints board bond breed breeding bug bugs build building buy camera catch chat chef chop chore chores clam clams climb climbing compost
        clothes clothing code codes coin collect collection color cook cooking cookware cost costs craft crafting
        crop crops crown currency daily decorate decorating decoration discover dish dishes dough dreamcrown dye
        earn effect effects energy event events exhausted expand explore farm farming favor favorite favorites fertiliser
        fertilizer fertilizers field fields find fish fishing flower flowers food footprint footprints forage foraging forest
        friend friends friendship fruit furniture gather gathering gift gifts give goal grade grades greenmarket
        grow growing guide guides habitat harvest harvesting hidden home hours house hybrid hybrids increase
        ingredient ingredients insect insects invite island islet islets item items jump level levels limit location
        locations loomix luca market material materials meal meals memo memos merchant mine mining mix money move
        multiplayer museum mushroom mushrooms mutation mutations neighbor neighbors net new night oar omnidex
        online open orders ore ores outfit outfits oven pack photo photos plan planet plant planting plot plots points pond
        price prices progress progression quality quest quests rain rare recipe recipes redeem refresh region
        repair request requests reset resident residents reward rewards river rivers room rooms sapling saplings seafood season
        seasons secret seed seeds sell selling shell shells shop shops skill skills snow snowfall soil spring
        sprinkler stage stamina star starmigo stars starsea starter stone stones storage story strength style summer swim task tasks
        terraforming tier time tips tired tool tools trade trait traits travel tree trees unlock unlocking upgrade
        upgrading vegetable vegetables vignette vignettes villager visit visiting visitors visits voyage voyages wallpaper water
        watering weather week weekly winter wood rebella guess guesses stein steine schätzen öffnen heute
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// These keep the question readable for the search without saying anything on their own.
    private static let joiningWords = Set("""
        a about and are at be before best between bigger can choose cut do does down during fast faster first for from get
        have how i in into is it last long make many more most much my need next no not of on or out play quickly
        raise should slow start the them this to today tonight up use what when where which who why with without
        work works you your
        """.split(whereSeparator: \.isWhitespace).map(String.init))
}
