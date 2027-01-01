import PlanetCore
import SwiftUI

/// A comparison lasts for this visit. Editing a count or marking a crop never reloads a table.
struct PlantingView: View {
    @Environment(\.gameNames) private var gameNames
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    @State private var comparison: PlantingComparison?
    @State private var fields: [CropFieldReport.Saved] = []
    @State private var counts: [String: String] = [:]
    @State private var planted: Set<String> = []
    @State private var failure: String?
    @State private var fieldNotice: String?
    @State private var attempt = 0
    @FocusState private var typing: Bool

    private var server: BeforeResetGuide.Server? {
        GameServerChoice.known(for: scope)
    }

    private var checkedSeeds: [String: Int] {
        counts.compactMapValues { text in
            guard let count = Int(text), count >= 0 else { return nil }
            return count
        }
    }

    var body: some View {
        GuidePage(.growing, title: "What should I plant?") {
            if let comparison {
                let answer = comparison.reporting(seedCounts: checkedSeeds, planted: planted.sorted(), fields: fields)
                Section {
                    Text(answer.guidance[0]).font(.headline)
                    if let notice = answer.notice { Text(notice.withPlainDates).font(.footnote) }
                    if let fieldNotice { Text(fieldNotice).font(.footnote) }
                    if !sample, let server { Text("\(server.title()) game time").font(.footnote) }
                    Text("Leave unchecked seeds blank. Enter 0 if you counted none. Your entries clear when you leave.")
                    DisclosureGroup("Watering, prices and featured weeks") {
                        ForEach(answer.guidance.dropFirst(), id: \.self) { Text($0) }
                    }
                    Text("Growing hours are unknown. Check the plot timer before planning for a featured week.")
                        .font(.footnote)
                }
                ForEach(answer.rows.indices, id: \.self) { index in
                    crop(answer.rows[index], table: answer.table)
                }
                if !answer.unmatched.isEmpty {
                    GuideSection("Check these crop names") {
                        ForEach(answer.unmatched.indices, id: \.self) { i in Text(answer.unmatched[i].withPlainDates) }
                    }
                }
                if !sample {
                    Section {
                        Link("Miracle Parade · Crops and seeds", destination: CropTable.source)
                        Link("Greenmarket calendar", destination: URL(string: "https://miracleparade.com/calendar")!)
                    }
                }
            } else if let failure {
                Text(failure)
                Button("Try again") { attempt += 1 }
            } else {
                ProgressView("Reading crops and featured weeks…")
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Done") { typing = false } }
        }
        .task(id: [gameNames.code, String(attempt)]) {
            comparison = nil
            failure = nil
            fieldNotice = nil
            do {
                let result = sample
                    ? try await CropTable.load(using: .examples(), language: gameNames.code).samplePlantingComparison()
                    : try await CatalogueReader.shared.plantingComparison(language: gameNames.code, server: server)
                if scope.role != nil {
                    do { fields = try await journal.read(scope).cropFields }
                    catch { fieldNotice = String(localized: "Couldn’t open saved beds. You can still compare crops.") }
                }
                try Task.checkCancellation()
                comparison = result
            } catch {
                if !Task.isCancelled { failure = PlayerError.message(error, fallback: "Couldn’t compare these planting choices. Check the crops and try again.") }
            }
        }
    }

    private func crop(_ row: PlantingComparison.Row, table: CropTable) -> some View {
        let key = row.english
        let count = counts[key] ?? ""
        return Section {
            Text(row.title).font(.headline)
            Text(row.facts.joined(separator: " · "))
            if let end = row.featuredThrough {
                Text("Featured now · through \(gameDate(end))")
            }
            if let week = row.nextWeek {
                Text("Next featured · \(gameDate(week.start)) to \(gameDate(week.end))")
            } else if row.hasCalendar {
                Text("No next featured week listed").foregroundStyle(.secondary)
            }
            if !row.savedFields.isEmpty {
                VStack(alignment: .leading) {
                    Text("Saved beds").font(.subheadline.bold())
                    ForEach(row.savedFields.indices, id: \.self) { i in Text(row.savedFields[i].withPlainDates) }
                }
            }
            NumberField(title: String(localized: "Seeds counted"), text: Binding(get: { counts[key] ?? "" }, set: { counts[key] = $0 }),
                        typing: $typing, spoken: String(localized: "Seeds counted for \(row.name)"))
                .accessibilityIdentifier("plant-seeds-\(key)")
            if !count.isEmpty && (Int(count) ?? -1) < 0 {
                Text("Enter a whole number of zero or more, or clear the count.")
            }
            Toggle("Already planted", isOn: Binding(get: { planted.contains(key) }, set: { checked in
                if checked { planted.insert(key) } else { planted.remove(key) }
            }))
            .accessibilityIdentifier("plant-planted-\(key)")
            ForEach(row.reports, id: \.self) { Text($0).font(.footnote) }
            NavigationLink("Plan seed shopping") {
                SeedShoppingView(table: table, sample: sample, journal: journal, scope: scope, counts: [key: "1"])
            }
            .accessibilityIdentifier("plant-shop-\(key)")
        }
    }

    /// The calendar gives wall times on the game clock. Format them without shifting to the phone's zone.
    private func gameDate(_ value: String) -> String {
        guard let date = try? Date.ISO8601FormatStyle().parse(value + "Z") else { return value }
        return date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: TimeZone(secondsFromGMT: 0)!))
    }
}

/// A direct, offline-friendly player path through the same public breeding table used by the MCP tool.
struct FlowerBreedingView: View {
    @Environment(\.gameNames) private var gameNames
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    @State private var guide: FlowerBreedingGuide?
    @State private var plan = PlayGoals()
    @State private var query = ""
    @State private var choices: [FlowerBreedingGuide.Flower] = []
    @State private var searched = false
    @State private var selectedID = ""
    @State private var steps: [FlowerBreedingGuide.Step] = []
    @State private var crosses: [FlowerBreedingGuide.Cross] = []
    @State private var plantCountText: [String: String] = [:]
    @State private var shopSeedNames: Set<String>?
    @State private var shopCheckFinished = false
    @FocusState private var editingPlant: String?
    @State private var error: String?
    @State private var bagNotice: String?
    @State private var attempt = 0

    var body: some View {
        GuidePage(.growing, title: "Flower breeding") {
            GuideSection("How a cross works") {
                Text("Plant two flowers of the same kind beside an empty space and water both each day. A new color may grow there later; it can take several tries, and the timing is unknown.")
                Text(FlowerBreedingGuide.pickingAdvice(copy: .player))
                DisclosureGroup("Transplanting and sources") {
                    Text("You can also transplant a whole flower. The linked HoYoLAB guide is from Final Beta, so check the current game.")
                    Link("Miracle Parade · Flower breeding", destination: URL(string: "https://miracleparade.com/data/flower-breeding")!)
                    Link("GameWith · Flower breeding", destination: URL(string: "https://gamewith.jp/petitplanet/582799")!)
                    Link("Biligame · Flower breeding", destination: URL(string: "https://wiki.biligame.com/xbgd/%E6%9D%82%E4%BA%A4")!)
                    Link("HoYoLAB · Final Beta flower guide", destination: URL(string: "https://www.hoyolab.com/article/46890496")!)
                }
            }
            if let guide {
                GuideSection("Choose a flower or color") {
                    TextField("Flower name or color", text: $query)
                        .submitLabel(.search)
                        .onSubmit { find(in: guide) }
                        .accessibilityIdentifier("flower-query")
                    Button("Find flowers") { find(in: guide) }
                        .buttonStyle(GuideMainButtonStyle())
                        .accessibilityIdentifier("flower-find")
                    if !choices.isEmpty {
                        ForEach(choices) { flower in
                            Button(flower.name) {
                                selectedID = flower.id
                                show(flower.id, in: guide)
                            }
                            .accessibilityIdentifier("flower-choice-\(flower.id)")
                            .foregroundStyle(GuidePagePalette.action)
                        }
                    } else if searched && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("No flowers match that search. Try another name or color.")
                            .font(.footnote)
                            .accessibilityIdentifier("flower-no-results")
                    } else if searched {
                        Text("Enter a flower name or color before searching.").font(.footnote)
                    } else {
                        Text("Search by a color to compare every matching flower, or browse the list below.")
                            .font(.footnote)
                    }
                }
                GuideSection("Flower list") {
                    DisclosureGroup("Browse all flowers") {
                        ForEach(guide.flowers) { flower in
                            Button(flower.name) {
                                query = flower.name
                                choices = [flower]
                                selectedID = flower.id
                                show(flower.id, in: guide)
                            }
                            .foregroundStyle(GuidePagePalette.action)
                        }
                    }
                }
                if let bagNotice { Text(bagNotice).font(.footnote) }
                if !steps.isEmpty, let target = choices.first(where: { $0.id == selectedID }) {
                    GuideSection("Starting path to \(target.name)") {
                        Text("Follow the steps from top to bottom. Bag counts are picked flowers. Enter whole plants currently in your garden; a blank field means unknown and 0 means none.")
                            .font(.footnote)
                        ForEach(steps, id: \.flower.id) { step in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(step.flower.name).font(.headline)
                                Text("Picked in bag: \(step.evidence)").font(.footnote)
                                TextField("Whole plants in garden (blank = unknown)",
                                          text: plantCountBinding(for: step.flower.id, guide: guide))
                                    .keyboardType(.numberPad)
                                    .focused($editingPlant, equals: step.flower.id)
                                    .accessibilityIdentifier("flower-plants-\(step.flower.id)")
                                Text("Need \(step.needed)")
                                if let count = step.plantsInBed, count >= step.needed {
                                    Text("Use the whole plants in your garden.")
                                } else if let seed = step.flower.seed {
                                    Text("Starting seed: \(seed)")
                                    Text("This color is listed as seed-grown; no parent pair is listed.").font(.footnote)
                                    if shopCheckFinished, !step.flower.hasShopOffer(in: shopSeedNames ?? []) {
                                        seedSource(for: step.flower)
                                    }
                                } else if let parents = step.parents {
                                    Text("Breed: \(parents.map(\.name).joined(separator: " + "))")
                                } else {
                                    Text("No parent pair is listed for this step.").font(.footnote)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                        let suggestions = steps.compactMap(\.seedSuggestion)
                        if steps.contains(where: {
                            $0.seedSuggestion != nil && $0.flower.hasShopOffer(in: shopSeedNames ?? [])
                        }) {
                            NavigationLink {
                                SeedShoppingLoader(journal: journal, scope: scope,
                                    initialCounts: Dictionary(suggestions.map { ($0.englishName, $0.quantity) },
                                                              uniquingKeysWith: +).mapValues { String($0) },
                                    suggestedSeedNames: Dictionary(suggestions.map { ($0.englishName, $0.name) },
                                                                   uniquingKeysWith: { first, _ in first }))
                            } label: {
                                GuideLinkLabel("Plan seed shopping", symbol: "basket")
                            }
                            .accessibilityIdentifier("flower-seed-shopping")
                        }
                    }
                }
                GuideSection("What can grow from my garden plants?") {
                    if crosses.isEmpty {
                        Text("No listed cross is confirmed by the whole plants reported in your garden. Picked flowers in your bag do not confirm a parent pair.")
                    } else {
                        ForEach(crosses) { cross in
                            Button {
                                query = cross.result.name
                                choices = [cross.result]
                                selectedID = cross.result.id
                                show(cross.result.id, in: guide)
                            } label: {
                                Text(verbatim: "\(cross.first.name) + \(cross.second.name) → \(cross.result.name)")
                            }
                            .foregroundStyle(GuidePagePalette.action)
                        }
                    }
                }
            } else if let error {
                Text(error)
                Button("Try again") { attempt += 1 }
            } else {
                ProgressView("Opening the flower table…")
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { editingPlant = nil }
            }
        }
        .task(id: [gameNames.code, String(attempt)]) {
            error = nil
            guide = nil
            bagNotice = nil
            choices = []
            searched = false
            selectedID = ""
            steps = []
            plantCountText = [:]
            shopSeedNames = nil
            shopCheckFinished = false
            do {
                let loaded = try await CatalogueReader.shared.flowerBreedingGuide(language: gameNames.code)
                var saved = PlayGoals()
                do { saved = try await journal.read(scope) }
                catch { bagNotice = String(localized: "Couldn’t open the saved bag. You can still browse flower pairs.") }
                try Task.checkCancellation()
                plan = saved
                guide = loaded
                crosses = loaded.possibleCrosses()
                let seedNames = try? await CatalogueReader.shared.flowerSeedShopNames(language: gameNames.code)
                try Task.checkCancellation()
                shopSeedNames = seedNames
                shopCheckFinished = true
            } catch {
                if !Task.isCancelled {
                    self.error = PlayerError.message(error, fallback: "Couldn’t open the flower guide. Check your connection and try again.")
                }
            }
        }
    }

    @ViewBuilder
    private func seedSource(for flower: FlowerBreedingGuide.Flower) -> some View {
        if shopSeedNames == nil {
            Text("Shop listings are unavailable.").font(.footnote)
        } else {
            Text("No published shop listing found.").font(.footnote)
        }
        Text("If you find a whole plant on a Starsea outing, check whether you can dig it up and replant it at home.")
            .font(.footnote)
            .accessibilityIdentifier("flower-transplant-source")
        if let source = flower.hexiaSeedSource {
            Text("Hexia’s Starsea Voyage Surprise Chest has a chance to contain these seeds.")
                .font(.footnote)
                .accessibilityIdentifier("flower-hexia-\(flower.id)")
            Link("StarNook · Hexia seed source", destination: source)
        }
    }

    private func find(in guide: FlowerBreedingGuide) {
        searched = true
        choices = guide.matches(query.trimmingCharacters(in: .whitespacesAndNewlines))
        selectedID = choices.count == 1 ? choices[0].id : ""
        steps = []
        if choices.count == 1 { show(choices[0].id, in: guide) }
    }

    private func show(_ id: String, in guide: FlowerBreedingGuide) {
        guard !id.isEmpty else { steps = []; return }
        do { steps = try guide.path(to: id, plan: plan, plantsInBed: reportedPlants) }
        catch {
            steps = []
            self.guide = nil
            self.error = PlayerError.message(error, fallback: "Couldn’t open the flower guide. Check your connection and try again.")
        }
    }

    private var reportedPlants: [String: Int] {
        plantCountText.compactMapValues { text in
            guard !text.isEmpty, let count = Int(text), count >= 0 else { return nil }
            return count
        }
    }

    private func plantCountBinding(for id: String, guide: FlowerBreedingGuide) -> Binding<String> {
        Binding(get: { plantCountText[id, default: ""] }, set: { value in
            guard value.isEmpty || Int(value).map({ $0 >= 0 }) == true else { return }
            plantCountText[id] = value
            show(selectedID, in: guide)
            crosses = guide.possibleCrosses(plantsInBed: reportedPlants)
        })
    }
}
