#if targetEnvironment(simulator)
import PlanetCore
import SwiftUI

/// Answer cards in states that are hard to reach by playing, for the picture journey.
///
/// Opened only on a simulator launched with `-AnswerCardPictures`. Every card is invented, shaped like the
/// operations' own cards, and drawn by the same view as a real answer. The buttons lead nowhere useful.
struct AnswerCardPictures: View {
    struct Page {
        let name: String
        let card: AnswerCard
    }

    @State private var index = 0
    private let pages = AnswerCardPictures.pages(at: .now)

    var body: some View {
        let page = pages[index]
        NavigationStack {
            ScrollView {
                AnswerCardView(card: page.card, scope: .personal, readings: [], goals: .device, sample: false)
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            // A new card starts at its top, wherever the last one was scrolled to.
            .id(index)
            .navigationTitle(page.name)
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                HStack {
                    Text(page.name).accessibilityIdentifier("answer-card-picture-name")
                    Spacer()
                    Button("Next picture") { index = (index + 1) % pages.count }
                        .accessibilityIdentifier("answer-card-picture-next")
                }
                .font(.footnote)
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(.bar)
            }
        }
    }

    nonisolated private static func plan(_ headline: String, figure: String?, minutes: AnswerCard.Minutes, steps: [AnswerCard.Row],
                             also: [String] = [], cautions: [String] = [], read: Date) -> AnswerCard {
        AnswerCard(kind: .visitPlan, eyebrow: "This visit", headline: headline, figure: figure,
                   picture: AnswerCard.Picture.minutes(minutes),
                   sections: [.init("Steps", rows: steps), .init("Also", rows: also.map { AnswerCard.Row($0) })],
                   cautions: cautions, evidence: [.init("Collections · Sample Planet Card", read)], actions: [.openPlan])
    }

    nonisolated private static func sale(_ headline: String, figure: String, choice: AnswerCard.Choice, sold: [AnswerCard.Row],
                             compared: [AnswerCard.Row] = [], cautions: [String] = [], counted: Date? = nil,
                             buyer: String? = "Sample Hill", ends: Date, now: Date) -> AnswerCard {
        var evidence = [AnswerCard.Evidence("Home shop read", now.addingTimeInterval(-720)),
                        AnswerCard.Evidence("Crop board read · 3 listings", now.addingTimeInterval(-600))]
        if let counted { evidence.append(.init("Oldest bag count", counted)) }
        var actions = [AnswerCard.Action.openMarket]
        if let buyer { actions.insert(.copyBuyerCode(buyer), at: 0) }
        return AnswerCard(kind: .sale, eyebrow: "Where to sell", headline: headline, figure: figure,
                          picture: AnswerCard.Picture.choice(choice),
                          sections: [.init("What to sell", rows: sold), .init("Compared with", rows: compared)],
                          cautions: cautions, evidence: evidence, expires: AnswerCard.Expiry("Buyer comparison ends", ends),
                          actions: actions)
    }

    nonisolated static func pages(at now: Date) -> [Page] {
        let read = now.addingTimeInterval(-172_800)
        let counted = now.addingTimeInterval(-7200)
        let later = now.addingTimeInterval(10_800)
        let wheatHome = AnswerCard.Row("2 × Wheat", mark: .ready, value: "34 Dough", details: [
            .init("At home · 17 Dough each"), .init("6 in the bag · keeping 4", counted: counted)])
        let potatoAway = AnswerCard.Row("8 × Potato", mark: .ready, value: "96 Dough", details: [
            .init("Buyer Sample Hill · 12 Dough each"), .init("8 in the bag", counted: counted)])
        let split = AnswerCard.Choice([
            .init("Split · home and Sample Hill", amount: "130 Dough", notes: ["1 stack with the buyer", "1 stack at home"],
                  badge: "Most Dough"),
            .init("Everything at home", amount: "114 Dough", notes: ["16 Dough less", "No trip"])])
        let orchard = AnswerCard.Row("Water the orchard", step: 1, value: "5 min", details: [.init("Your priority 5 of 5")])
        let fishing = AnswerCard.Row("Go fishing", step: 2, value: "10 min", details: [.init("Your priority 3 of 5")])

        return [
            Page(name: "Plan · minutes and steps", card: plan(
                "First: Water the orchard", figure: "15 of 20 min", minutes: .init(available: 20, steps: [5, 10, nil]),
                steps: [orchard, fishing,
                        .init("Open Fish in your Omnidex", step: 3, value: "Time unknown", details: [.init("7 of 8 discoveries")])],
                cautions: ["Outside this budget: Build the long pier"], read: read)),
            Page(name: "Plan · over the time, long words", card: plan(
                "Wheat sells for 17 Dough at home until the prices change", figure: "24 of 20 min",
                minutes: .init(available: 20, steps: [nil, 4, 12, 8, nil]),
                steps: [.init("Wheat sells for 17 Dough at home until the prices change", step: 1,
                              details: [.init("Watched price · Wheat at or above 15 Dough")]),
                        .init("Say good morning to every Neighbor on the square", step: 2, value: "4 min",
                              details: [.init("You added this step")]),
                        .init("Gießkanne auffüllen und alle Obstbäume im Garten wässern", step: 3, value: "12 min",
                              details: [.init("Your priority 5 of 5")]),
                        .init("Go fishing", step: 4, value: "8 min", details: [.init("Your priority 3 of 5")]),
                        .init("Open Fish in your Omnidex", step: 5, value: "Time unknown", details: [.init("7 of 8 discoveries")])],
                read: read)),
            Page(name: "Plan · no time given", card: plan(
                "First: Tidy the workshop", figure: "5 min planned", minutes: .init(available: nil, steps: [nil, 5, nil]),
                steps: [.init("Tidy the workshop", step: 1, value: "Time unknown", details: [.init("Your priority 4 of 5")]),
                        orchard.renumbered(2),
                        .init("Open Fish in your Omnidex", step: 3, value: "Time unknown", details: [.init("7 of 8 discoveries")])],
                read: read)),
            Page(name: "Sale · a trip beside home", card: sale(
                "Check buyer Sample Hill before traveling.", figure: "Total: 130 Dough", choice: split,
                sold: [wheatHome, potatoAway], counted: counted, ends: later, now: now)),
            Page(name: "Sale · one destination", card: sale(
                "Sell the priced stacks at home.", figure: "Total: 34 Dough",
                choice: .init([.init("Everything at home", amount: "34 Dough",
                                     notes: ["No trip", "No buyer on the crop board bids on these stacks"])]),
                sold: [wheatHome], counted: counted, buyer: nil, ends: later, now: now)),
            Page(name: "Sale · a trip adds nothing", card: sale(
                "Sell the priced stacks at home.", figure: "Total: 114 Dough",
                choice: .init([
                    .init("Everything at home", amount: "114 Dough", notes: ["No trip"], badge: "No trip needed"),
                    .init("With a buyer", amount: "No gain", notes: ["None of the 3 buyers compared pays more for these stacks"])]),
                sold: [wheatHome, .init("8 × Potato", mark: .ready, value: "80 Dough", details: [
                    .init("At home · 10 Dough each"), .init("8 in the bag", counted: counted)])],
                counted: counted, buyer: nil, ends: later, now: now)),
            Page(name: "Sale · prices ended", card: sale(
                "Check buyer Sample Hill before traveling.", figure: "Total: 130 Dough", choice: split,
                sold: [wheatHome, potatoAway], counted: counted, ends: now.addingTimeInterval(-900), now: now)),
            Page(name: "Sale · a count in doubt, a bid missing", card: sale(
                "Check buyer Sample Hill before traveling.", figure: "Known subtotal: 130 Dough",
                choice: .init([
                    .init("Split · home and Sample Hill", amount: "130 Dough",
                          notes: ["1 stack with the buyer", "1 stack at home", "Known subtotal · 1 stack without a bid"],
                          badge: "Most Dough"),
                    .init("At home", amount: "34 Dough", notes: ["2 stacks without a home bid", "No trip"])],
                    doubts: ["1 stack needs a recount. These totals assume the old count."]),
                sold: [.init("2 × Wheat", mark: .check, value: "34 Dough", details: [
                           .init("At home · 17 Dough each"), .init("6 in the bag · keeping 4", counted: counted),
                           .init("Recount before selling. A recipe or gift may have used some.")]),
                       potatoAway,
                       .init("3 × Pear", mark: .check, value: "No confirmed bid", details: [.init("3 in the bag", counted: counted)])],
                cautions: ["Recheck before selling: Wheat. You may have used some for a recipe or gift. "
                           + "This estimate assumes the counts still match."],
                counted: counted, ends: later, now: now)),
            Page(name: "Sale · toward a target", card: sale(
                "Check buyer Sample Hill before traveling.", figure: "Total: 104 Dough",
                choice: .init([
                    .init("Buyer Sample Hill", amount: "104 Dough", notes: ["1 stack with the buyer", "8 units sold"],
                          badge: "Fewest units"),
                    .init("At home", amount: "102 Dough", notes: ["10 units sold · 2 more", "No trip"])]),
                sold: [.init("8 × Potato", mark: .ready, value: "104 Dough", details: [
                    .init("Buyer Sample Hill · 13 Dough each"), .init("12 in the bag", counted: counted)])],
                compared: [.init("Target 100 Dough · 8 units · 4 Dough over."),
                           .init("Stay home · 10 units instead of 8", details: [
                               .init("6 × Wheat · home at 17 each · 102 Dough"), .init("Home proceeds · 102 Dough")])],
                counted: counted, ends: later, now: now)),
            Page(name: "Sale · longer words", card: sale(
                "Prüfe Käufer Sample Hill, bevor du losreist.", figure: "Gesamt: 1.250 Dough",
                choice: .init([
                    .init("Aufgeteilt · zu Hause und Sample Hill", amount: "1.250 Dough",
                          notes: ["1 Stapel beim Käufer", "1 Stapel zu Hause"], badge: "Meiste Dough"),
                    .init("Alles zu Hause", amount: "1.090 Dough", notes: ["160 Dough weniger", "Keine Reise"])]),
                sold: [.init("20 × Weizen", mark: .ready, value: "340 Dough", details: [.init("Zu Hause · 17 Dough pro Stück")]),
                       .init("70 × Steckrübe", mark: .ready, value: "910 Dough", details: [.init("Käufer Sample Hill · 13 Dough pro Stück")])],
                ends: later, now: now)),
            Page(name: "Catches · three collection states", card: AnswerCard(
                kind: .catchNow, eyebrow: "What can I catch?", headline: "Catches for these conditions",
                summary: ["River · evening"],
                sections: [
                    .init("Still needed", rows: [.init("Lantern Minnow", mark: .short, value: "Still needed",
                          details: [.init("River bend · matches a listed window")])]),
                    .init("No saved mark", rows: [.init("Pebble Darter", mark: .check, value: "No saved mark",
                          details: [.init("Check the weather in game")])]),
                    .init("Already discovered or donated", rows: [.init("Copper Eel", mark: .ready, value: "Donated")]),
                ], cautions: ["Excerpt · See the written answer or guide for more."], actions: [.openCatchGuide])),
            Page(name: "Shops · budget and uncertain end", card: AnswerCard(
                kind: .shopping, eyebrow: "Where do I buy it?", headline: "Offers within your budget",
                figure: "500 Footprints", summary: ["Saved balance · Check in game"],
                sections: [
                    .init("Regular listings", rows: [.init("Paper Lantern", value: "320 Footprints",
                          details: [.init("Sample Square · homewares")])]),
                    .init("Temporary or introductory offers", rows: [.init("Pearl Lamp", mark: .check, value: "450 Footprints",
                          details: [.init("Sample Pop-up"), .init("Offer end unconfirmed · Check in game")])]),
                ], cautions: ["Each offer fits on its own."], evidence: [.init("Bag count", counted)], actions: [.openShopGuide])),
            Page(name: "Shops · a saved shelf has ended", card: AnswerCard(
                kind: .shopping, eyebrow: "Where do I buy it?", headline: "Saved shop sightings",
                sections: [
                    .init("Home seed shelf", rows: [
                        .init("Recorded shelf period", deadline: now.addingTimeInterval(-900)), .init("Pear Seed"),
                    ]),
                    .init("Visiting seed board", rows: [.init("No saved reading", mark: .check)]),
                ], cautions: ["Prices and quantities are unknown on these displays. Check stock in game."],
                evidence: [.init("Home seed shelf", counted)], actions: [.openShopGuide])),
            Page(name: "Dough · compare four approaches", card: AnswerCard(
                kind: .dough, eyebrow: "Earn Dough tonight", headline: "Compare ways to earn Dough",
                picture: .choice(.init([
                    .init("Sell · 3 spare Wheat", amount: "17 Dough each", notes: ["Crop bid · Recheck before selling"]),
                    .init("Catch · Copper Eel", amount: "90 Dough at one star", notes: ["River · check collection marks"]),
                    .init("Gather · River Ore", amount: "15 Dough each", notes: ["Check access and season"]),
                    .init("Cook · Pear Tart", amount: "About 34–40 Dough per dish", notes: ["Ingredients sold raw · 32 Dough"]),
                ])), summary: ["Listed prices and estimates. What you can earn in a visit is unknown."],
                cautions: ["Excerpt · See the written answer for all options and what to keep."],
                expires: .init("Quoted crop bids end", now.addingTimeInterval(-900)), actions: [.openDoughGuide])),
            Page(name: "Reset · a past bid and an open task", card: BeforeResetGuide(
                now: now, server: nil, localZone: .current, reportedReset: later
            ).card([
                .init("Water the sample garden", by: later),
                .init("Recheck the displayed crop bid before selling", by: now.addingTimeInterval(-900)),
                .init("Check for unclaimed rewards", by: nil, needsCheck: true),
            ], minutes: 30)),
            Page(name: "Reset · clock unknown", card: BeforeResetGuide(
                now: now, server: nil, localZone: .current, reportedReset: nil
            ).card([.init("Check the game server or the reset time shown in game", by: nil, needsCheck: true)], minutes: nil)),
        ]
    }
}

private extension AnswerCard.Row {
    func renumbered(_ step: Int) -> Self {
        var row = self
        row.step = step
        return row
    }
}
#endif
