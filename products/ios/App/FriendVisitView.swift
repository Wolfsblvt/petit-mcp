import PlanetCore
import SwiftUI

/// How visits work comes first and needs nothing. What to bring reads the public tables and, on a planet, its saved bag.
struct FriendVisitView: View {
    let context: TonightContext
    @Environment(\.gameNames) private var gameNames
    @State private var hosting = false
    @State private var advice: [String]?
    @State private var failure: String?
    @State private var attempt = 0

    private static let source = URL(string: "https://miracleparade.com/guides/trading-and-gifting")!
    private static let playerGifts = URL(string: "https://gamenavi.net/petit-planet/guides/friendship-surprise-box/")!
    private static let illustratedGifts = URL(string: "https://petitplanet-guide.com/friend-gifts/")!

    var body: some View {
        GuidePage(.tonight, title: "Visit a friend") {
            if context.sample { Text("Sample planet · fictional tables for practice").font(.footnote) }
            Section {
                Picker("Who visits?", selection: $hosting) {
                    Text("I’m going there").tag(false)
                    Text("They’re coming here").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            GuideSection("How visits work") { rows(FriendVisitGuide.steps(hosting: hosting)) }
            GuideSection(hosting ? "Get ready" : "What to bring") {
                if let advice {
                    rows(advice)
                } else if let failure {
                    Text(failure)
                    Button("Try again") { attempt += 1 }
                } else {
                    ProgressView("Checking the public tables…")
                }
            }
            Section {
                Link("Miracle Parade · Visits and gifts", destination: Self.source)
                Link("GameNavi · Gifts between players", destination: Self.playerGifts)
                Link("Illustrated guide · Gifts between players", destination: Self.illustratedGifts)
            }
        }
        .task(id: [gameNames.code, String(hosting), String(attempt)]) { await load() }
    }

    private func rows(_ lines: [String]) -> some View {
        let money = GameMoney.name("Dough", language: gameNames.code)
        return ForEach(lines.indices, id: \.self) { GuideFactLine(lines[$0].withPlainDates, money: money) }
    }

    private func load() async {
        advice = nil
        failure = nil
        do {
            let visit = try await context.open()
            var question = CatchGuide.Question()
            question.language = gameNames.code
            // The player's own galaxy says nothing about a friend's planet.
            if hosting { question.useHome(HomeGalaxy(plan: visit.plan, readings: context.readings)) }
            let lines = try await visit.reader.friendVisitPage(hosting: hosting, plan: visit.plan, question: question)
            try Task.checkCancellation()
            advice = [visit.notice].compactMap { $0 } + lines
        } catch {
            if !Task.isCancelled { failure = PlayerError.message(error, fallback: "Couldn’t check what to bring. Try again.") }
        }
    }
}
