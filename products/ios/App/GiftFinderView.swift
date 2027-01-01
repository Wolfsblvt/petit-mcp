import PlanetCore
import SwiftUI

/// Start with one item, then see the planet's Neighbors before the rest of the catalogue.
struct GiftFinderView: View {
    @Environment(\.gameNames) private var gameNames
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    let readings: [PlanetReading]
    @State private var draft = ""
    @State private var planet: GiftFinder.Planet?
    @State private var bagNotice: String?
    @State private var request: String?
    @State private var answer: GiftFinder.Answer?
    @State private var failure: String?
    @State private var attempt = 0
    @FocusState private var typing: Bool

    private var name: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// The two gifts in the sample calendar, as the search accepts them.
    private var sampleItems: (String, String) {
        (gameNames.name("crop.1", fallback: "Wheat"), gameNames.name("sample.1", fallback: "Plum Lantern"))
    }

    var body: some View {
        GuidePage(.neighbors, title: "Who would like this?") {
            Section {
                TextField("Item name", text: $draft)
                    .focused($typing)
                    .submitLabel(.search)
                    .onSubmit { search(name) }
                    .accessibilityIdentifier("gift-item-name")
                Button("Find Neighbors") { search(name) }.disabled(name.isEmpty)
            } footer: {
                Text(sample ? String(localized: "Try \(sampleItems.0) or \(sampleItems.1) from the sample planet.")
                     : String(localized: "Use the game name or English. Your search stays on this device."))
            }
            if let bagNotice { Text(bagNotice).font(.footnote) }
            if let planet, request == nil {
                let items = planet.bag
                GuideSection("From your bag") {
                    if items.isEmpty { Text("No counted items to choose from. Try a name above.") }
                    ForEach(items.indices, id: \.self) { index in
                        let item = items[index]
                        Button {
                            search(item.item)
                        } label: {
                            VStack(alignment: .leading) {
                                Text(gameNames.playerStack(item.stack))
                                Text("\(item.stack.quantity) counted · \(item.stack.observedAt.formatted())")
                                    .font(.footnote).foregroundStyle(.secondary)
                                if item.stack.observedAt > planet.now || planet.plan.needsRecount(item.stack, ingredientID: item.item) {
                                    Text("Recount before gifting").font(.footnote)
                                }
                            }
                        }
                        .accessibilityIdentifier("gift-bag-\(item.stack.catalogueItemID ?? item.stack.id)")
                    }
                }
            }
            if let answer {
                if let notice = answer.notice { Text(notice.withPlainDates).font(.footnote) }
                result(answer.outcome)
            } else if let failure {
                Text(failure)
                Button("Try again") { attempt += 1 }
            } else if request != nil {
                ProgressView("Checking gift preferences…")
            }
            if request != nil, scope.role != nil {
                Button("Choose from your bag") { clear() }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: draft) { _ in
            request = nil
            answer = nil
            failure = nil
        }
        .task(id: [request ?? "", gameNames.code, String(attempt)]) {
            failure = nil
            answer = nil
            if let role = scope.role { await readPlanet(role) }
            guard !Task.isCancelled, let request else { return }
            do {
                let result = sample
                    ? GiftFinder.sampleLookup(request, visits: try NeighborGuide.sampleVisits(from: sampleCalendar()), planet: planet,
                                              names: gameNames, copy: .player)
                    : try await GiftFinder.lookup(request, using: .shared, planet: planet, language: gameNames.code, copy: .player)
                try Task.checkCancellation()
                answer = result
            } catch {
                if !Task.isCancelled { failure = PlayerError.message(error, fallback: "Couldn’t complete this check. Try again.") }
            }
        }
    }

    private func readPlanet(_ role: PlanetReading.Role) async {
        do {
            let plan = try await journal.read(scope)
            try Task.checkCancellation()
            let now = Date.now
            let card = PlanetReading.rosterForPlanning(in: readings.filter { $0.role == role }, at: now).card
            let clock = BeforeResetGuide(now: now, server: GameServerChoice.known(for: scope), localZone: .current, reportedReset: nil)
            planet = GiftFinder.Planet(card: card, plan: plan, giftCutoff: clock.gameDayStart, now: now)
            bagNotice = nil
        } catch {
            guard !Task.isCancelled else { return }
            planet = nil
            bagNotice = String(localized: "Couldn’t open this planet’s bag. You can still search by name.")
        }
    }

    private func search(_ item: String) {
        guard !item.isEmpty else { return }
        typing = false
        request = item
    }

    private func clear() {
        draft = ""
        request = nil
        answer = nil
        failure = nil
    }

    @ViewBuilder private func result(_ outcome: GiftFinder.Answer.Outcome) -> some View {
        switch outcome {
        case .choose(let choices):
            GuideSection("Which item do you mean?") {
                ForEach(choices.indices, id: \.self) { index in
                    let choice = choices[index]
                    Button { search(choice.id) } label: {
                        VStack(alignment: .leading) {
                            Text(choice.name)
                            Text([choice.kind, choice.catalogueNumber, choice.id].compactMap { $0 }.joined(separator: " · "))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("gift-choice-\(choice.id)")
                }
            }
        case .notFound:
            Text(sample ? String(localized: "Try \(sampleItems.0) or \(sampleItems.1).") : String(localized: "No item with that name. Try the name as it appears in the game."))
        case .missing:
            Text("Miracle Parade no longer lists this item. Try its name as it appears in the game.")
        case .matches(let matches):
            Section {
                Text(sample ? gameNames.name(matches.id, fallback: matches.itemName) : matches.itemName).font(.headline)
                if !sample { Text(matches.traits).font(.footnote) }
            }
            if !sample && !matches.sourcedTips.isEmpty {
                GuideSection("Gift tips") {
                    ForEach(matches.sourcedTips.indices, id: \.self) { index in
                        giftTip(matches.sourcedTips[index])
                    }
                }
            }
            if let heading = matches.rosterHeading {
                GuideSection("On your planet") {
                    Text(heading.withPlainDates).font(.footnote)
                    reactions(matches.local)
                    ForEach(matches.rosterNotes, id: \.self) { Text($0.withPlainDates) }
                    if matches.needsClock { Text("Game server unknown. Check today’s gifts in game.") }
                }
            } else if !sample && bagNotice == nil {
                ForEach(matches.rosterNotes, id: \.self) { Text($0) }
            }
            Section {
                reactions(matches.others)
                if matches.others.isEmpty { Text("No other Neighbor has a listed reaction to this item.") }
                if !matches.noReaction.isEmpty {
                    Text("No listed reaction · \(matches.noReaction.formatted(.list(type: .and).locale(PlayerLanguage.locale)))")
                }
                if !matches.noPreferences.isEmpty {
                    Text("No gift preferences published · \(matches.noPreferences.formatted(.list(type: .and).locale(PlayerLanguage.locale)))")
                }
            } header: {
                GuideHeading(matches.rosterHeading == nil ? String(localized: "Neighbors") : String(localized: "Other Neighbors"))
            } footer: {
                Text("A missing reaction is unknown. A trait is a clue. Check before giving a gift.")
            }
            if !sample {
                Section {
                    DisclosureGroup("How reactions are compared") { Text(GiftFinder.coverage(copy: .player)) }
                    Link("Miracle Parade · Neighbors", destination: GiftFinder.neighborSource)
                }
            }
        }
    }

    private func giftTip(_ tip: GiftFinder.SourcedTip) -> some View {
        let sources = tip.sources.compactMap { source -> URL? in
            guard let url = URL(string: source), url.scheme == "https", url.host != nil else { return nil }
            return url
        }
        return VStack(alignment: .leading, spacing: 4) {
            Text(tip.neighbor).font(.headline)
            Text(tip.evidence(copy: .player)).font(.footnote).foregroundStyle(.secondary)
            if !tip.how.isEmpty { Text(tip.how) }
            if !tip.why.isEmpty { Text(tip.why).font(.subheadline) }
            if !sources.isEmpty {
                DisclosureGroup("Gift sources") {
                    ForEach(sources.indices, id: \.self) { index in
                        let source = sources[index]
                        Link(destination: source) { Text(source.host ?? source.absoluteString) }
                    }
                }
                .font(.subheadline)
            }
        }
    }

    private func reactions(_ rows: [GiftFinder.Line]) -> some View {
        ForEach(rows.indices, id: \.self) { index in
            let row = rows[index]
            VStack(alignment: .leading, spacing: 4) {
                Text("\(sample ? gameNames.neighbor(named: row.name) : row.name) · \(row.reaction.reviewTitle)").font(.headline)
                let details = row.details(copy: .player)
                if !details.isEmpty { Text(details.joined(separator: " · ")).font(.subheadline) }
                ForEach(row.reasons.indices, id: \.self) { i in Text(row.reasons[i].text(copy: .player)) }
            }
        }
    }
}

private extension GiftFinder.Reaction {
    var reviewTitle: String {
        switch self {
        case .loved: String(localized: "loved")
        case .liked: String(localized: "liked")
        case .mixed: String(localized: "mixed")
        case .disliked: String(localized: "disliked")
        case .unknown: String(localized: "unknown")
        }
    }
}
