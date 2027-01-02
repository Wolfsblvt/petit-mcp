import PlanetCore
import PlanetTools
import SwiftUI
import UIKit

func sampleCalendar() throws -> Data {
    guard let file = Bundle.main.url(forResource: "sample-birthdays", withExtension: "json") else {
        throw CocoaError(.fileNoSuchFile)
    }
    return try Data(contentsOf: file)
}

private struct GiftClues: View {
    let hints: NeighborGuide.Hints

    var body: some View {
        GuideSection("Gift clues") {
            ForEach(hints.lines(copy: .player), id: \.self) { line in Text(line) }
            Link("PetitPlanet.tools", destination: hints.guide)
            Link("Petit Planet Wiki", destination: hints.wiki)
        }
    }
}

/// One individually listed gift, with a source only when its public catalogue entry names one.
private struct ListedGiftLabel: View {
    @Environment(\.gameNames) private var gameNames
    let gift: NeighborGuide.Gift
    let visit: NeighborGuide.Visit

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(gameNames.playerName(gift.id, fallback: gift.title))
            if let source = visit.giftSources[gift.id] {
                Text("Listed source: \(source)").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("listed-gift-" + gift.id)
    }
}

struct NeighborGuideView: View {
    @Environment(\.gameNames) private var gameNames
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    let rosterCard: PlanetReading?
    let readings: [PlanetReading]
    @State private var draft: String
    @State private var query = ""
    @State private var request: UUID?
    @State private var matches: [NeighborGuide.Neighbor] = []
    @State private var examples: [NeighborGuide.Visit] = []
    @State private var preview: NeighborGuide.Visit?
    @State private var loading = false
    @State private var notice: String?
    @State private var selection: GiftSelection?
    @FocusState private var typing: Bool

    private struct GiftSelection {
        let neighbor: NeighborGuide.Neighbor
        let visit: NeighborGuide.Visit?
    }

    init(journal: PlayGoalJournal = .device, scope: PlayGoalScope = .personal, sample: Bool = false,
         initialName: String = "", rosterCard: PlanetReading? = nil, readings: [PlanetReading] = []) {
        self.journal = journal
        self.scope = scope
        self.sample = sample
        self.rosterCard = rosterCard
        self.readings = readings.isEmpty ? [rosterCard].compactMap { $0 } : readings
        _draft = State(initialValue: initialName)
    }

    var body: some View {
        Group {
            if UIDevice.current.userInterfaceIdiom == .pad {
                TabletDetailColumns(hasSelection: selection != nil) {
                    neighborList
                } detail: {
                    Group {
                        if let selection {
                            VStack(alignment: .leading, spacing: 0) {
                                Button("Back to Neighbors") { self.selection = nil }
                                    .frame(minHeight: 44)
                                    .padding(.horizontal)
                                giftDetail(selection, inline: true)
                                    .id(selection.neighbor.id)
                            }
                        } else {
                            Text("Choose a Neighbor to read their gift guide.")
                                .foregroundStyle(.secondary)
                                .padding()
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    // The column beside the list is the same paper, also before a Neighbor is chosen.
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(GuidePagePalette.ground)
                    .foregroundStyle(GuidePagePalette.ink, GuidePagePalette.quiet)
                    .tint(GuidePagePalette.action)
                }
            } else {
                neighborList
            }
        }
        .task {
            guard sample, examples.isEmpty else { return }
            do { examples = try NeighborGuide.sampleVisits(from: sampleCalendar()) }
            catch { notice = String(localized: "Couldn’t open the sample gifts.") }
        }
        .task(id: request) {
            guard request != nil else { return }
            do {
                let result: [NeighborGuide.Neighbor]
                if sample {
                    result = try NeighborGuide.sampleVisits(from: sampleCalendar()).filter { visit in
                        SampleNames.matches(query, english: visit.neighbor.title,
                                            language: GameLanguage(rawValue: gameNames.code) ?? .eng)
                            || visit.gifts.contains { SampleNames.matches(query, english: $0.title,
                                                                          language: GameLanguage(rawValue: gameNames.code) ?? .eng) }
                    }.map(\.neighbor)
                } else {
                    result = try await NeighborGuide.shared.search(query, language: gameNames.code)
                }
                try Task.checkCancellation()
                matches = result
                if matches.isEmpty { notice = String(localized: "No matching Neighbors. Try another name.") }
                if !sample {
                    let exact = result.filter { neighbor in
                        [neighbor.title, neighbor.title(in: gameNames.code)].contains {
                            $0.compare(query, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
                        }
                    }
                    let match = exact.count == 1 ? exact.first : (result.count == 1 ? result.first : nil)
                    if let match {
                        let visit = try await NeighborGuide.shared.visit(match.slug, language: gameNames.code)
                        try Task.checkCancellation()
                        preview = visit
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                let fallback: String.LocalizationValue = matches.isEmpty
                    ? "Couldn’t search for Neighbors. Try again when you’re online."
                    : "Couldn’t read this Neighbor’s gifts. Open their page to try again."
                notice = PlayerError.message(error, fallback: fallback)
            }
            loading = false
        }
    }

    private var neighborList: some View {
        GuidePage(.neighbors, title: "Neighbor gift guide") {
            Section {
                TextField("Neighbor name", text: $draft).focused($typing).submitLabel(.search).onSubmit(search)
                Button("Find Neighbor", action: search).disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if !sample {
                    let matches = EasyGifts.matches(draft)
                    QuickGiftLink(journal: journal, scope: scope, slug: matches.count == 1 ? matches.first : nil)
                }
            } footer: {
                Text("Find listed gifts by game name. Your search stays on this device.")
            }
            if let preview, !preview.lovedGifts.isEmpty {
                GuideSection("Loved gifts") {
                    ForEach(preview.lovedGifts) { gift in ListedGiftLabel(gift: gift, visit: preview) }
                }
            }
            if loading { ProgressView("Finding Neighbors…") }
            if let notice { Text(notice).foregroundStyle(.secondary) }
            if !matches.isEmpty {
                GuideSection("Matches for “\(query)”") {
                    ForEach(matches) { neighbor in
                        neighborLink(displayName(neighbor), neighbor: neighbor,
                                     visit: preview?.neighbor.id == neighbor.id ? preview
                                        : examples.first { $0.neighbor.id == neighbor.id })
                    }
                }
            }
            if !sample, !loading, !query.isEmpty,
               let hints = (preview?.hints ?? NeighborGuide.giftHints(for: query)) {
                GiftClues(hints: hints)
            }
            NavigationLink {
                GiftFinderView(journal: journal, scope: scope, sample: sample, readings: readings)
            } label: { GuideLinkLabel("Who would like this?", symbol: "gift") }
            if scope.role != nil, !sample {
                NavigationLink {
                    NeighborGiftRoundView(journal: journal, scope: scope, rosterCard: rosterCard)
                } label: { GuideLinkLabel("Plan gifts for the whole round", symbol: "map") }
            }
            if !sample {
                NavigationLink { NeighborWardrobeView() } label: {
                    GuideLinkLabel("Clothing gifts, outfits and dyeing", symbol: "tshirt")
                }
            }
            if !examples.isEmpty {
                Section {
                    ForEach(examples, id: \.neighbor.id) { example in
                        neighborLink(String(localized: "Try a gift for \(displayName(example.neighbor))"),
                                     neighbor: example.neighbor, visit: example)
                    }
                } header: { GuideHeading("Sample planet") } footer: {
                    Text("Practice offline with fictional gifts. Both friends like Wheat from the sample recipes.")
                }
            }
            // The guide may not list someone the player has met. Their Bond can still be kept.
            if !sample, scope.role != nil, !query.isEmpty, !loading, matches.isEmpty {
                NavigationLink("Bond for \(query)") {
                    GuidePage(.neighbors, title: query) {
                        NeighborBondSection(name: query, names: [query], journal: journal, scope: scope)
                    }
                }
            }
            if !sample {
                Section {
                    DisclosureGroup("Who moves in next?") {
                        MoveInCheck(journal: journal, scope: scope, readings: readings)
                    }
                }
            }
        }
        .scrollDismissesKeyboard(.immediately)
    }

    @ViewBuilder private func neighborLink(_ title: String, neighbor: NeighborGuide.Neighbor, visit: NeighborGuide.Visit? = nil) -> some View {
        let choice = GiftSelection(neighbor: neighbor, visit: visit)
        if UIDevice.current.userInterfaceIdiom == .pad {
            let selected = selection?.neighbor.id == neighbor.id
            Button(title) { selection = choice }
                .listRowBackground(selected ? GuidePagePalette.chosen : GuidePagePalette.slip)
                .accessibilityAddTraits(selected ? .isSelected : [])
        } else {
            NavigationLink(title) { giftDetail(choice) }
        }
    }

    private func giftDetail(_ choice: GiftSelection, inline: Bool = false) -> some View {
        NeighborGiftView(neighbor: choice.neighbor, journal: journal, scope: scope, sample: sample,
                         initialVisit: choice.visit, inline: inline)
    }

    private func search() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        typing = false
        query = text
        matches = []
        preview = nil
        notice = nil
        loading = true
        request = UUID()
    }

    private func displayName(_ neighbor: NeighborGuide.Neighbor) -> String {
        let name = gameNames.name(neighbor.id, fallback: neighbor.title(in: gameNames.code))
        guard sample else { return name }
        return SampleNames.display(name, language: GameLanguage(rawValue: gameNames.code) ?? .eng)
    }
}

/// A saved wish and the guide read the same dated facts each time they open.
struct MoveInCheck: View {
    @Environment(\.gameNames) private var gameNames
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let readings: [PlanetReading]
    var wish: MoveInWish? = nil
    @State private var comparison: MoveIn?
    @State private var selected = ""
    @State private var perk = ""
    @State private var galaxy = ""
    @State private var bond = ""
    @State private var encounters = ""
    @State private var date = Date.now
    @State private var message: String?
    @State private var busy = false
    @FocusState private var counting: Bool

    private var choice: MoveIn.Candidate? {
        comparison?.candidates.first { $0.id == (wish?.id ?? selected) }
    }

    /// The comparison keeps exact times for Sprout. A player reads ordinary dates.
    private func readable(_ text: String) -> String {
        text.replacing(#/\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z/#) { stamp in
            (try? Date(String(stamp.output), strategy: .iso8601))?.formatted(date: .abbreviated, time: .shortened)
                ?? String(stamp.output)
        }
    }

    private var name: String {
        choice?.english ?? wish?.name ?? selected.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        // A list drops this row once it scrolls away, so saving reads the plan again by itself.
        Text(MoveIn.warning(copy: .player)).task(id: gameNames.code) { await reload() }
        if let comparison {
            Text(readable(comparison.roster))
            Text(readable(comparison.galaxy))
            if let wish {
                let name = choice?.name ?? gameNames.name(wish.id, fallback: wish.name)
                Text("\(name) · Saved \(wish.savedAt.formatted())")
            }
            if wish == nil {
                TextField("Perk or skill", text: $perk)
                let interest = perk.trimmingCharacters(in: .whitespacesAndNewlines)
                Text(comparison.suggestion(perk: interest.isEmpty ? nil : interest, copy: .player))
                if !comparison.candidates.isEmpty {
                    Picker("Neighbor", selection: $selected) {
                        Text("Choose a Neighbor").tag("")
                        ForEach(comparison.candidates) { candidate in
                            Text(candidate.seen ? String(localized: "\(candidate.name) · Seen on Card") : candidate.name).tag(candidate.id)
                        }
                    }
                } else {
                    TextField("Neighbor name", text: $selected)
                }
            }
            if let choice {
                Text(readable(choice.details(copy: .player)))
                if choice.goal == nil && wish == nil {
                    Button("Save move-in goal for \(choice.name)") {
                        busy = true
                        Task { @MainActor in
                            defer { busy = false }
                            do {
                                _ = try await journal.saveMoveIn(choice, in: scope)
                                message = String(localized: "Saved in your play plan. Nothing changed in game.")
                                await reload()
                            } catch { message = String(localized: "Couldn’t save the goal. Try again.") }
                        }
                    }.disabled(busy)
                }
            } else if comparison.candidates.isEmpty || wish != nil {
                Text("Check the name in Starcove. The move-in list is unavailable for this choice.")
            }
            ForEach(comparison.unmatched, id: \.self) { Text(readable($0)) }
            inputs
            DisclosureGroup("How moving in works") {
                Text(MoveIn.route(copy: .player))
                Text(MoveIn.shared(copy: .player))
                Text("Card favor and visits are separate from Bond. Purchases are decoration examples. Co-build costs come later.")
                if comparison.sources.contains("Unavailable") {
                    Text("Part of the guide couldn’t be read. Details missing here are unknown.")
                }
                Link("Invitation guide", destination: URL(string: MoveIn.guide)!)
            }
            Button("Check again") { checkAgain() }.disabled(busy)
        } else if message == nil {
            ProgressView("Checking the move-in list…")
        } else {
            Button("Try again") { checkAgain() }.disabled(busy)
        }
        if let message { Text(message).foregroundStyle(.secondary) }
    }

    private var inputs: some View {
        DisclosureGroup("Record what I saw") {
            Picker("Galaxy", selection: $galaxy) {
                Text("Leave unchanged").tag("")
                Text("Hexia").tag("Hexia")
                Text("Taffeh").tag("Taffeh")
            }
            if !name.isEmpty {
                TextField("Bond level", text: $bond).keyboardType(.numberPad).focused($counting)
                TextField("Starsea encounters", text: $encounters).keyboardType(.numberPad).focused($counting)
                Text("A new reading replaces the previous one for \(name). Leave unknown counts blank.")
            }
            DatePicker("Observed", selection: $date, in: ...Date.now)
            Button("Save report") { record() }
                .disabled(busy || (galaxy.isEmpty && (name.isEmpty || (bond.isEmpty && encounters.isEmpty))))
        }
        .onChange(of: selected) { _ in
            bond = ""
            encounters = ""
        }
    }

    @MainActor private func record() {
        let map = galaxy.isEmpty ? nil : MoveInGalaxy(name: galaxy, observedAt: date)
        let report = bond.isEmpty && encounters.isEmpty ? nil :
            MoveInProgress(neighbor: name, bond: Int(bond), encounters: Int(encounters), observedAt: date)
        guard (bond.isEmpty || Int(bond) != nil), (encounters.isEmpty || Int(encounters) != nil) else {
            message = String(localized: "Use whole numbers or leave the field blank.")
            return
        }
        counting = false
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                try await journal.recordMoveIn(report, galaxy: map, in: scope)
                message = String(localized: "Saved on this device.")
                bond = ""
                encounters = ""
                galaxy = ""
                await reload()
            } catch PlayGoalJournal.InputError.changedPlan {
                message = String(localized: "A newer reading is saved. Check its date before trying again.")
            } catch { message = String(localized: "Couldn’t save. Check the counts and observation time.") }
        }
    }

    private func checkAgain() {
        busy = true
        Task { @MainActor in
            defer { busy = false }
            await reload()
        }
    }

    @MainActor private func reload() async {
        do {
            let plan = try await journal.read(scope)
            let result = try await MoveIn.load(language: gameNames.code, readings: readings, plan: plan, copy: .player)
            try Task.checkCancellation()
            comparison = result
            // A typed name or a selected ID remains the player's choice during a reload.
            if let wish { selected = wish.id }
            if message == "Couldn’t open this plan." { message = nil }
        } catch {
            if !Task.isCancelled { message = String(localized: "Couldn’t open this plan.") }
        }
    }
}

private struct ReportNeighborGiftSheet: View {
    let name: String
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let didSave: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var gift: String
    @State private var dateOnly = false
    @State private var time = Date.now
    @State private var saving = false
    @State private var failure: String?

    init(name: String, initialGift: String?, journal: PlayGoalJournal, scope: PlayGoalScope, didSave: @escaping () -> Void) {
        self.name = name
        self.journal = journal
        self.scope = scope
        self.didSave = didSave
        _gift = State(initialValue: initialGift ?? "")
    }

    private var report: ReportedGift? {
        let label = gift.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...300).contains(label.count), time <= .now else { return nil }
        let timing: ReportedGift.Timing = dateOnly ? .day(containing: time, in: .current) : .instant(time)
        return ReportedGift(name: name, gift: label, timing: timing)
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Gift I gave", text: $gift)
                Toggle("I only know the date", isOn: $dateOnly)
                DatePicker(dateOnly ? "Date given" : "When you gave it", selection: $time, in: ...Date.now,
                           displayedComponents: dateOnly ? .date : [.date, .hourAndMinute])
                Text("Report a gift only after giving it in game. This keeps a history for your next round.").font(.footnote)
                if dateOnly { Text("A new date-only report for this Neighbor on the same day replaces the earlier date-only report.").font(.footnote) }
                if let failure { Text(failure) }
                if saving { ProgressView("Saving gift report…") }
            }
            .disabled(saving)
            .navigationTitle("Gift for \(name)")
            .navigationBarTitleDisplayMode(.inline)
            .barStays()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save gift report", action: save).disabled(saving || report == nil)
                }
            }
            .interactiveDismissDisabled(saving)
        }
    }

    @MainActor private func save() {
        guard let report else { return }
        saving = true
        failure = nil
        Task {
            defer { saving = false }
            do {
                try await journal.recordGift(report, in: scope)
                didSave()
                dismiss()
            } catch {
                failure = String(localized: "Couldn’t save the gift. Check the date and try again.")
            }
        }
    }
}

private struct NeighborWardrobeView: View {
    enum Topic: String, CaseIterable {
        case clothing = "clothing_gifts", outfits = "outfit_suggestions", dye

        var title: String {
            switch self {
            case .clothing: String(localized: "Give clothing")
            case .outfits: String(localized: "Suggest an outfit")
            case .dye: String(localized: "Dye hair or furniture")
            }
        }
    }

    @State private var topic = Topic.clothing
    @State private var answer: (Topic, String)?
    @State private var failure: String?
    @State private var attempt = 0

    var body: some View {
        GuidePage(.neighbors, title: "Neighbor wardrobe") {
            Picker("Topic", selection: $topic) {
                ForEach(Topic.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            if let answer, answer.0 == topic { Text(answer.1).textSelection(.enabled) }
            else if let failure {
                Text(failure)
                Button("Try again") { attempt += 1 }
            } else { ProgressView("Reading the wardrobe guide…") }
        }
        .task(id: [topic.rawValue, String(attempt)]) { await load(topic) }
    }

    private func load(_ selected: Topic) async {
        failure = nil
        do {
            let session = try await LocalPlanetSession.openGuides()
            do {
                let catalogue = try await session.catalogue()
                let result = try await catalogue.perform("get_neighbor_wardrobe_guide", argumentsJSON: "{\"topic\":\"\(selected.rawValue)\"}")
                await session.close()
                guard !Task.isCancelled, topic == selected else { return }
                answer = (selected, result)
            } catch {
                await session.close()
                throw error
            }
        } catch {
            if !Task.isCancelled { failure = String(localized: "Couldn’t read this wardrobe guide. Try again.") }
        }
    }
}

/// Plan one bag for the selected planet and report actual gifts afterward.
struct NeighborGiftRoundView: View {
    @Environment(\.gameNames) private var gameNames
    private struct Options: Equatable {
        let cutoff: Date?
        let names: [String]?
        let lowestFavorFirst: Bool
        let reserves: [String: Int]
    }

    private struct Check {
        let id = UUID()
        let options: Options
    }

    private struct GiftToReport: Identifiable {
        let name: String
        let suggestion: String?
        var id: String { name }
    }

    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let rosterCard: PlanetReading?
    @State private var savedCard: PlanetReading?
    @State private var cardNotice: String?
    @State private var gameServer: BeforeResetGuide.Server?
    @State private var confirmStart = false
    @State private var startAt = Date.now
    @State private var names = ""
    @State private var lowestFavorFirst = false
    @State private var reserves: [PantryReserve] = []
    @State private var check: Check?
    @State private var result: (options: Options, plan: NeighborGuide.GiftRoundPlan)?
    @State private var nameNote: String?
    @State private var failure: String?
    @State private var reportSelection: GiftToReport?
    @State private var reported = false
    @State private var giftNotice: String?
    @State private var needsCheck = false

    init(journal: PlayGoalJournal, scope: PlayGoalScope, rosterCard: PlanetReading?) {
        self.journal = journal
        self.scope = scope
        self.rosterCard = rosterCard
        _savedCard = State(initialValue: rosterCard?.role == scope.role ? rosterCard : nil)
    }

    private var candidateNames: [String] {
        names.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    private var namesValid: Bool { candidateNames.count <= 100 && candidateNames.allSatisfy { $0.count <= 300 } }

    private var gameClock: BeforeResetGuide {
        BeforeResetGuide(now: .now, server: gameServer, localZone: .current, reportedReset: nil)
    }

    private var options: Options? {
        guard namesValid, let counts = PantryReserve.quantities(reserves), !confirmStart || startAt <= .now else { return nil }
        let names = candidateNames
        return Options(cutoff: confirmStart ? startAt : gameClock.gameDayStart, names: names.isEmpty ? nil : names,
                       lowestFavorFirst: lowestFavorFirst, reserves: counts)
    }

    var body: some View {
        GuidePage(.neighbors, title: "Neighbor gift round") {
            GuideSection("This planet") {
                if let savedCard, savedCard.observedAt > Date.now {
                    Text("Check the roster observation time · \(savedCard.observedAt.formatted()). You can enter names confirmed in game.")
                } else if let savedCard, let roster = savedCard.roster {
                    Text("\(roster.names.count) names on the saved roster · \(savedCard.observedAt.formatted())")
                    let coverage = roster.coverage(copy: .player)
                    if !coverage.isEmpty { Text(coverage).font(.footnote).foregroundStyle(.secondary) }
                    Text("Check who is present and eligible in game.").font(.footnote).foregroundStyle(.secondary)
                } else {
                    Text("No dated roster is available. You can enter the names you confirmed in game.")
                }
                if let cardNotice { Text(cardNotice).font(.footnote).foregroundStyle(.secondary) }
            }
            Group {
                GuideSection("Round options") {
                    Toggle("Use a custom gift round start", isOn: $confirmStart)
                    if confirmStart {
                        DatePicker("Round start (local time)", selection: $startAt, in: ...Date.now)
                    } else {
                        Picker("Game server", selection: $gameServer) {
                            Text("Unknown").tag(nil as BeforeResetGuide.Server?)
                            ForEach(BeforeResetGuide.Server.allCases, id: \.self) { server in
                                Text(server.title()).tag(Optional(server))
                            }
                        }
                        if let start = gameClock.gameDayStart {
                            Text("Game day started \(start.formatted()) · published server schedule.")
                                .font(.footnote).foregroundStyle(.secondary)
                            if let words = gameClock.inWords { Text(words).font(.footnote).foregroundStyle(.secondary) }
                        } else {
                            Text("Choose the server or enter a round start to use earlier gift reports.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    Toggle("Lowest favor first", isOn: $lowestFavorFirst)
                    DisclosureGroup("Choose specific Neighbors") {
                        TextField("One name per line", text: $names, axis: .vertical)
                            .accessibilityLabel("One name per line").lineLimit(2...5)
                        Text("Leave empty to use this planet’s saved roster.").font(.footnote).foregroundStyle(.secondary)
                        if !namesValid { Text("Use up to 100 names, with no more than 300 characters per name.").font(.footnote) }
                    }
                }
                PantryReserveOptions(journal: journal, scope: scope, reserves: $reserves)
            }.disabled(check != nil)
            if check != nil {
                ProgressView("Checking the roster, gifts and pantry…")
                Button("Stop check") { check = nil }
            } else {
                Button("Check gifts for this round", action: start).disabled(options == nil)
            }
            if let failure { Text(failure) }
            if let giftNotice { Text(giftNotice).font(.footnote) }
            if needsCheck { Text("The journal changed. Check the round again before packing.").font(.footnote) }
            if let result, result.options == options { round(result.plan) }
        }
        .scrollDismissesKeyboard(.immediately)
        .onAppear { if needsCheck { start() } }
        .onChange(of: gameNames.code) { _ in
            if check == nil, let result, result.options == options { start() }
        }
        .task(id: [check?.id.uuidString ?? "", gameNames.code]) { await run() }
        .task { await loadCard() }
        .sheet(item: $reportSelection, onDismiss: {
            if reported {
                reported = false
                start()
            }
        }) { selection in
            ReportNeighborGiftSheet(name: selection.name, initialGift: selection.suggestion,
                                    journal: journal, scope: scope) {
                giftNotice = String(localized: "Recorded your gift to \(selection.name).", locale: PlayerLanguage.locale)
                reported = true
            }
        }
    }

    @ViewBuilder private func round(_ plan: NeighborGuide.GiftRoundPlan) -> some View {
        GuideSection("One bag for the round") {
            ForEach(Array(plan.summary.dropFirst().enumerated()), id: \.offset) { _, line in Text(line) }
        }
        if !plan.alreadyReported.isEmpty {
            GuideSection("Gifts already reported") {
                ForEach(Array(plan.alreadyReported.enumerated()), id: \.offset) { _, line in Text(line) }
            }
        }
        ForEach(plan.stops) { stop in
            GuideSection(stop.heading) {
                ForEach(Array(stop.lines.enumerated()), id: \.offset) { _, line in Text(line).textSelection(.enabled) }
                if let visit = stop.visit {
                    NavigationLink("Open gift guide for \(stop.visit?.neighbor.title(in: gameNames.code) ?? stop.name)") {
                        NeighborGiftView(neighbor: visit.neighbor, journal: journal, scope: scope, sample: false,
                                         initialVisit: visit, journalChanged: { needsCheck = true })
                    }
                }
                Button("Record a gift I gave to \(stop.visit?.neighbor.title(in: gameNames.code) ?? stop.name)") {
                    reportSelection = GiftToReport(name: stop.name, suggestion: stop.suggestedGiftName)
                }
            }
        }
        if !plan.needsGiftCheck.isEmpty {
            GuideSection("Check whether a gift is still needed") {
                ForEach(plan.needsGiftCheck) { stop in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(stop.heading).font(.headline)
                        ForEach(Array(stop.lines.enumerated()), id: \.offset) { _, line in Text(line).textSelection(.enabled) }
                    }
                }
            }
        }
        ForEach(Array(plan.notes.enumerated()), id: \.offset) { _, line in Text(line).font(.footnote).textSelection(.enabled) }
        if let nameNote { Text(nameNote).font(.footnote) }
        NavigationLink("Clothing gifts, outfits and dyeing") { NeighborWardrobeView() }
    }

    private func start() {
        guard let options else { return }
        result = nil
        failure = nil
        needsCheck = false
        check = Check(options: options)
    }

    private func loadCard() async {
        do {
            let cards = try await DeviceJournal.connectedCards.connectedReadings(in: scope)
            guard !Task.isCancelled else { return }
            let readings = (cards ?? []).filter { $0.role == scope.role } + [savedCard].compactMap { $0 }
            let roster = PlanetReading.rosterForPlanning(in: readings, at: .now)
            savedCard = roster.card ?? readings.first { $0.roster != nil }
            cardNotice = roster.card != nil ? roster.pending.map { String(localized: "Check the later roster’s observation time · \($0.formatted()).", locale: PlayerLanguage.locale) } : nil
        } catch {
            if !Task.isCancelled { cardNotice = String(localized: "Couldn’t read this planet’s connected Card. Any saved roster shown here is a fallback.") }
        }
    }

    private func run() async {
        guard let current = check else { return }
        defer { if !Task.isCancelled && check?.id == current.id { check = nil } }
        do {
            await loadCard()
            try Task.checkCancellation()
            // Name stacks the plan holds only by ID. The named copy is for this answer and is never saved.
            let (plan, names) = await RecipeGuide.shared.naming(try await journal.read(scope))
            nameNote = names
            let options = current.options
            let report = try await NeighborGuide.shared.planGiftRound(card: savedCard, in: plan, recipes: .shared,
                since: options.cutoff, candidates: options.names, lowestFavorFirst: options.lowestFavorFirst, keeping: options.reserves,
                language: gameNames.code, copy: .player)
            guard !Task.isCancelled, check?.id == current.id else { return }
            result = (options, report)
        } catch {
            guard !Task.isCancelled, check?.id == current.id else { return }
            failure = PlayerError.message(error, fallback: "Couldn’t check this gift round. Check your choices and try again.")
        }
    }
}

struct ResidentBirthdayView: View {
    @Environment(\.gameNames) private var gameNames
    let card: PlanetReading
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    var changed: (PlayGoals) -> Void = { _ in }
    @State private var saving = false
    @State private var date: Date?
    @State private var guide: NeighborGuide.BirthdayCalendar?
    @State private var examples: [NeighborGuide.Visit] = []
    @State private var plan: PlayGoals?
    @State private var failure: String?
    @State private var attempt = 0

    var body: some View {
        TimelineView(.everyMinute) { clock in
            calendarList(at: clock.date)
        }
        .task(id: [String(attempt), gameNames.code]) {
            failure = nil
            do {
                let latest = try await journal.read(scope)
                if let plan, plan != latest { changed(latest) }
                plan = latest
                if sample && guide != nil { return }
                if sample {
                    let data = try sampleCalendar()
                    examples = try NeighborGuide.sampleVisits(from: data)
                    guide = try JSONDecoder().decode(NeighborGuide.BirthdayCalendar.self, from: data)
                } else {
                    let calendar = try await NeighborGuide.shared.birthdays(language: gameNames.code)
                    try Task.checkCancellation()
                    guide = calendar
                }
            } catch {
                if !Task.isCancelled { failure = PlayerError.message(error, fallback: "Couldn’t complete this Neighbor check. Check the details and try again.") }
            }
        }
    }

    private func calendarList(at now: Date) -> some View {
        // Start the practice week on the sample resident's birthday in every time zone.
        let start = date ?? (sample ? NeighborGuide.BirthdayCalendar.gameDate("2026-01-05") ?? card.observedAt : now)
        return GuidePage(.neighbors, title: "Resident birthdays") {
            Section {
                DatePicker("In-game date", selection: Binding(get: { start },
                                                            set: { date = $0 }), displayedComponents: .date)
                    .environment(\.calendar, Calendar(identifier: .gregorian))
            } footer: {
                Text(sample ? String(localized: "Practice with fictional birthdays from the sample planet.") :
                        String(localized: "Uses the public calendar from Miracle Parade. Your roster stays on this device."))
            }
            if let failure {
                Text(failure)
                Button("Try again") { attempt += 1 }
            } else if let guide, let plan, let roster = card.roster {
                let week = guide.week(starting: start, roster: roster, plan: plan, now: now)
                Section {
                    if let next = week.nextVisit {
                        Text("Birthday stop · \(next.neighbor.title(in: gameNames.code))").font(.headline)
                    }
                    if week.occasions.isEmpty { Text("No confirmed birthdays in this week.") }
                    ForEach(week.occasions) { day in
                        let title = day.date + " · " + day.neighbor.title(in: gameNames.code)
                        let example = examples.first { $0.neighbor.id == day.id }
                        if !sample || example != nil {
                            NavigationLink(title) {
                                NeighborGiftView(neighbor: day.neighbor, journal: journal, scope: scope,
                                                 sample: sample, initialVisit: example)
                            }
                        } else { Text(title) }
                        if !sample, let occasion = guide.reminderOccasion(id: day.id, from: now) {
                            NavigationLink("Remind me") { PublicBirthdaysView(focusedReminder: occasion) }
                        }
                        if let gift = day.gift { Text(gameNames.playerPackingNote(gift)).foregroundStyle(.secondary) }
                        if let stop = day.visit {
                            if stop.visitedToday { Text("Visited today").foregroundStyle(.secondary) }
                            NeighborVisitButton(stop: stop, journal: journal, scope: scope, saving: $saving) { updated in
                                self.plan = updated
                                changed(updated)
                            }
                        }
                    }
                } header: { GuideHeading("Seven days from this date") } footer: {
                    Text("\(card.source) · \(card.observedAt.formatted())\nCheck presence and gift availability in game.")
                    if week.occasions.contains(where: { $0.visit != nil }) {
                        Text("Visits follow today on this device. Marking a visit leaves gift plans open.")
                    }
                }
                let gifts = week.giftGoalIDs
                if let first = gifts.first {
                    Section {
                        Text(plan.packRecipes([], giftGoals: gifts, names: gameNames).playerNextAction)
                        NavigationLink("Check birthday gifts in my bag") {
                            RecipeBagView(goalID: first, journal: journal, scope: scope, sample: sample,
                                          countsChanged: { updated in
                                              self.plan = updated
                                              changed(updated)
                                          }, include: Array(gifts.dropFirst()))
                        }
                        .disabled(saving)
                    } header: { GuideHeading("Pack for the week") } footer: {
                        Text("Counts one gift per open birthday plan in date order. Visits don’t confirm delivery. Your counts stay unchanged.")
                    }
                }
                if !week.gaps.isEmpty {
                    GuideSection("Couldn’t confirm") {
                        ForEach(week.gaps(copy: .player), id: \.self) { Text($0) }
                    }
                }
            } else { ProgressView("Opening birthdays…") }
        }
    }
}

struct NeighborGiftView: View {
    @Environment(\.gameNames) private var gameNames
    let neighbor: NeighborGuide.Neighbor
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    var initialVisit: NeighborGuide.Visit?
    var inline = false
    var journalChanged: () -> Void = {}
    @State private var selectedGift: String?
    @State private var saving = false
    @State private var saveNotice: String?
    @State private var visit: NeighborGuide.Visit?
    @State private var pastimes: NeighborGuide.Pastimes?
    @State private var bagPlan: PlayGoals?
    @State private var counting: NeighborGuide.Favorite?
    @State private var bagUnavailable = false
    @State private var failure: String?
    @State private var attempt = 0
    @State private var reporting = false

    private var favorites: [NeighborGuide.Favorite] {
        guard let visit, let bagPlan else { return [] }
        return visit.favorites(in: bagPlan)
    }

    var body: some View {
        let name = gameNames.name(neighbor.id, fallback: neighbor.title)
        let title = sample ? SampleNames.display(name, language: GameLanguage(rawValue: gameNames.code) ?? .eng) : name
        // Beside the list of Neighbors on iPad, the sky card carries the name and that list keeps the title bar.
        GuidePage(.neighbors, title: title, besideIndex: inline) {
            if !sample, EasyGifts.guide[neighbor.slug] != nil {
                QuickGiftLink(journal: journal, scope: scope, slug: neighbor.slug)
            }
            if let visit, !visit.lovedGifts.isEmpty {
                giftSection(.loved, visit: visit)
            } else if let visit, !visit.hasGiftTastes {
                GuideAnswer("No favorite gifts are listed for \(title)") {
                    Text("The game data lists gift tastes for resident Neighbors, not for this character.")
                }
            } else if visit == nil && failure == nil {
                ProgressView("Reading gift preferences…")
            }
            if scope.role != nil, !sample {
                NeighborBondSection(name: neighbor.title, names: neighbor.bondNames, journal: journal, scope: scope, displayName: title)
            }
            if scope.role != nil {
                Button("Record a gift I gave") { reporting = true }
            }
            if let recent = bagPlan?.possibleLastGifts(for: neighbor.title), !recent.isEmpty {
                GuideSection(recent.count == 1 ? String(localized: "Last reported gift") : String(localized: "Possible last gifts")) {
                    ForEach(Array(recent.enumerated()), id: \.offset) { row in Text(row.element.report(copy: .player)) }
                }
            }
            if let visit {
                if let birthday = visit.birthdayTitle { LabeledContent("Birthday", value: birthday) }
                if !visit.gifts.isEmpty {
                    Section {
                        if let bagPlan, let choices = visit.giftOptions(in: bagPlan, favorites: favorites) {
                            Button("Variety-first · \(choices.variety.gift.title)") { selectedGift = choices.variety.id }
                            Text(choices.variety.detail(localTime: true, copy: .player)).font(.footnote)
                            Button("Surplus-first · \(choices.surplus.gift.title)") { selectedGift = choices.surplus.id }
                            Text("Possible repeat · \(choices.surplus.detail(localTime: true, copy: .player))").font(.footnote)
                        } else if let choice = favorites.first(where: \.canSuggest) {
                            Button("Choose \(choice.gift.title) · \(choice.gift.reaction.reviewTitle)") {
                                selectedGift = choice.id
                            }
                            Text(choice.detail(localTime: true, copy: .player)).font(.footnote)
                        } else if bagUnavailable {
                            Text("Couldn’t read this planet’s bag. Check your counts in game.").font(.footnote)
                        } else if !favorites.isEmpty {
                            Text("No spare favorite confirmed. Check the counts below or choose a gift yourself.").font(.footnote)
                        }
                        Picker("Gift to bring", selection: $selectedGift) {
                            Text("Choose a gift").tag(nil as String?)
                            ForEach(visit.gifts) { gift in
                                Text("\(gift.title) · \(gift.reaction.reviewTitle)").tag(Optional(gift.id))
                            }
                        }
                        .wholeChoiceAtLargeText()
                        .accessibilityIdentifier("gift-choice")
                        .onChange(of: selectedGift) { _ in saveNotice = nil }
                        Button("Save gift visit") {
                            guard let selectedGift else { return }
                            saving = true
                            Task { @MainActor in
                                defer { saving = false }
                                do {
                                    let goal = try await journal.planGiftVisit(visit, giftID: selectedGift, in: scope)
                                    saveNotice = goal.giftVisit.map { String(localized: "Saved for this visit: \($0.giftName)") }
                                    journalChanged()
                                } catch PlayGoalJournal.InputError.ambiguousGoal {
                                    saveNotice = String(localized: "Several visits to this Neighbor are open. Finish the earlier visit first.")
                                } catch { saveNotice = String(localized: "Couldn’t save the visit. Try again.") }
                            }
                        }.disabled(selectedGift == nil || saving)
                        if let saveNotice { Text(saveNotice).font(.footnote) }
                        NavigationLink(scope.role == nil ? String(localized: "Open My play plan") : String(localized: "Open this planet’s plan")) {
                            PlayPlanView(journal: journal, scope: scope, sample: sample)
                        }
                    } header: { GuideHeading("Plan a visit") } footer: {
                        if !favorites.isEmpty {
                            Text("Suggestions allow for other open gifts and each open recipe’s saved batch with known ingredients. Check grades in game.")
                        }
                        Text(sample ? String(localized: "The sample keeps visits while this planet is open.") :
                             String(localized: "Saving another gift changes what you’ll bring on the open visit."))
                    }
                }
                if visit.gifts.isEmpty && visit.hasGiftTastes { Text("No individual gifts are listed for this Neighbor.") }
                if visit.hasGiftTastes {
                    NavigationLink("Compare possible gifts") {
                        NeighborGiftComparisonView(visit: visit, sample: sample)
                    }
                }
                if !sample && visit.hasGiftTastes {
                    NavigationLink("Explore cooking alternatives") {
                        NeighborCookingView(visit: visit, journal: journal, scope: scope)
                    }
                }
                if let hints = visit.hints { GiftClues(hints: hints) }
                let facts = visit.profileFacts.filter { $0 != NeighborGuide.Visit.noGiftTastes }
                if !facts.isEmpty {
                    GuideSection("Neighbor profile · Miracle Parade") {
                        ForEach(facts, id: \.self) { Text(visit.shown($0)) }
                    }
                }
                if let pastimes, !pastimes.entries.isEmpty {
                    Section {
                        ForEach(pastimes.entries) { entry in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(entry.activity)
                                Text(entry.displayDetail).font(.footnote).foregroundStyle(.secondary)
                            }.accessibilityElement(children: .combine)
                        }
                        Link(pastimes.more > 0 ? String(localized: "\(pastimes.more) more on Miracle Parade", locale: PlayerLanguage.locale)
                             : String(localized: "View on Miracle Parade"),
                             destination: NeighborGuide.Pastimes.source)
                    } header: { GuideHeading("What they do all day") } footer: { Text(NeighborGuide.Pastimes.note(copy: .player)) }
                }
                ForEach(NeighborGuide.Reaction.allCases.filter { $0 != .loved }, id: \.self) { reaction in
                    giftSection(reaction, visit: visit)
                }
                if visit.namesUnavailable { Text("Some names are unavailable. Their catalogue IDs are shown.").font(.footnote) }
                Section {
                    if let source = visit.source { Link("View on Miracle Parade", destination: source) }
                    else { Text("Sample planet · fictional gift preferences") }
                } footer: { Text("An unlisted gift has an unknown reaction. Check your bag and today’s gift availability.") }
            } else if let failure {
                Text(failure)
                Button("Try again") { attempt += 1 }
                if !sample, let hints = NeighborGuide.giftHints(for: neighbor.slug) { GiftClues(hints: hints) }
            }
        }
        .sheet(isPresented: $reporting) {
            ReportNeighborGiftSheet(name: neighbor.title,
                initialGift: visit?.gifts.first(where: { $0.id == selectedGift })?.title,
                journal: journal, scope: scope) {
                    attempt += 1
                    journalChanged()
                }
        }
        .sheet(item: $counting, onDismiss: { attempt += 1 }) { choice in
            IngredientCountSheet(name: choice.gift.title, record: choice.count, sample: sample) { quantity, takenAt in
                let updated = try await journal.countFavorite(choice, quantity: quantity, in: scope, screenshotTakenAt: takenAt)
                bagPlan = updated
                journalChanged()
            }
        }
        .task(id: [String(attempt), gameNames.code]) {
            failure = nil
            do {
                if let initialVisit, sample || (attempt == 0 && initialVisit.language == gameNames.code) { visit = initialVisit }
                else {
                    let result = try await NeighborGuide.shared.visit(neighbor.slug, language: gameNames.code)
                    try Task.checkCancellation()
                    visit = result
                }
            } catch { if !Task.isCancelled { failure = PlayerError.message(error, fallback: "Couldn’t complete this Neighbor check. Check the details and try again.") } }
        }
        .task(id: [String(attempt), gameNames.code]) {
            // An extra: the visit stays usable when this table can't be read.
            guard !sample,
                  let read = try? await NeighborGuide.shared.pastimes(of: neighbor, language: gameNames.code),
                  !Task.isCancelled else { return }
            pastimes = read
        }
        .task(id: attempt) {
            guard scope.role != nil else { return }
            do {
                let plan = try await journal.read(scope)
                try Task.checkCancellation()
                bagPlan = plan
                bagUnavailable = false
            } catch {
                guard !Task.isCancelled else { return }
                bagPlan = nil
                bagUnavailable = true
            }
        }
    }

    @ViewBuilder private func giftSection(_ reaction: NeighborGuide.Reaction, visit: NeighborGuide.Visit) -> some View {
        let gifts = visit.gifts.filter { $0.reaction == reaction }
        if !gifts.isEmpty {
            GuideSection(reaction == .loved ? String(localized: "Loved gifts") : reaction.reviewTitle) {
                ForEach(gifts) { gift in
                    if let choice = favorites.first(where: { $0.id == gift.id }), choice.canCount {
                        Button { counting = choice } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                LabeledContent(gift.title, value: choice.count == nil ? String(localized: "Count") : String(localized: "Update count"))
                                if let source = visit.giftSources[gift.id] {
                                    Text("Listed source: \(source)").font(.footnote).foregroundStyle(.secondary)
                                }
                                Text(choice.detail(localTime: true, copy: .player)).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityIdentifier("favorite-" + gift.id)
                    } else {
                        ListedGiftLabel(gift: gift, visit: visit)
                        if let choice = favorites.first(where: { $0.id == gift.id }) {
                            Text(choice.detail(localTime: true, copy: .player)).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

}

private struct NeighborBondSection: View {
    let name: String
    let names: Set<String>
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    var displayName: String? = nil
    @State private var plan: PlayGoals?
    @State private var editor: Editor?
    @State private var composingFlowerMemory = false
    @State private var message: String?

    private struct Editor: Identifiable {
        let id = UUID()
        var previous: NeighborBondReport?
    }

    private var reports: [NeighborBondReport] {
        let keys = Set(names.map(RecipeGuide.catalogueNameKey))
        return (plan?.bondReports ?? []).filter { keys.contains(RecipeGuide.catalogueNameKey($0.neighbor)) }
            .sorted { ($0.instant ?? .distantPast) > ($1.instant ?? .distantPast) }
    }

    var body: some View {
        Section {
            if let reading = plan?.bondReading(for: names) {
                if let level = reading.level {
                    Text("Bond \(level)")
                    Text(reading.observedAt.map { reading.source + " · " + $0.formatted() }
                         ?? String(localized: "\(reading.source) · Observation time unknown"))
                        .foregroundStyle(.secondary)
                    if let advice = NeighborBonds.friendshipFlowerAdvice(bond: level, copy: .player) {
                        Text(advice)
                        Link("Friendship Flower guide", destination: NeighborBonds.friendshipFlowerGuide)
                        Button("Write about the bloom") { composingFlowerMemory = true }
                            .sheet(isPresented: $composingFlowerMemory) {
                                let neighbor = displayName ?? name
                                WriteMemoryPage(scope: scope, name: String(localized: "This planet’s journal"),
                                    writingPrompt: String(localized: "What would you like to remember about the Friendship Flower with \(neighbor)?")) { _ in }
                            }
                    }
                } else {
                    Text(reading.source)
                }
            } else if plan != nil {
                Text("No Bond reading saved.")
            }
            // List hands a section's modifiers to every row, so the sheet and the first read stay on this one.
            Button("Record Bond level") { editor = Editor() }
                .task(id: name) { await reload() }
                .sheet(item: $editor) { selection in
                    NeighborBondEditor(name: name, previous: selection.previous, journal: journal, scope: scope) {
                        await reload()
                    }
                }
            if !reports.isEmpty {
                DisclosureGroup("Saved Bond readings") {
                    ForEach(reports) { report in
                        Button {
                            editor = Editor(previous: report)
                        } label: {
                            VStack(alignment: .leading) {
                                Text("Bond \(report.bondLevel)")
                                Text(report.source.title(copy: .player) + " · " + (report.instant?.formatted() ?? report.observedAt))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            if let message { Text(message).foregroundStyle(.secondary) }
        } header: {
            GuideHeading("Bond")
        } footer: {
            Text("Record the level you saw in Starcove. The favor shown on the Planet Card is separate.")
        }
    }

    private func reload() async {
        do {
            plan = try await journal.read(scope)
            message = nil
        } catch {
            message = String(localized: "Couldn’t open this planet’s saved Bond readings.")
        }
    }
}

private struct NeighborBondEditor: View {
    @Environment(\.dismiss) private var dismiss
    let name: String
    let previous: NeighborBondReport?
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let onChange: @MainActor () async -> Void
    @State private var level: String
    @State private var date: Date
    @State private var source: SnowfallReport.Source
    @State private var busy = false
    @State private var confirmForget = false
    @State private var message: String?

    init(name: String, previous: NeighborBondReport?, journal: PlayGoalJournal, scope: PlayGoalScope,
         onChange: @escaping @MainActor () async -> Void) {
        self.name = name
        self.previous = previous
        self.journal = journal
        self.scope = scope
        self.onChange = onChange
        _level = State(initialValue: previous.map { String($0.bondLevel) } ?? "")
        _date = State(initialValue: previous?.instant ?? .now)
        _source = State(initialValue: previous?.source ?? .playerReport)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(name) {
                    TextField("Bond level", text: $level).keyboardType(.numberPad)
                    DatePicker("Seen at", selection: $date, in: ...Date.now)
                    Picker("Source", selection: $source) {
                        ForEach(SnowfallReport.Source.allCases, id: \.self) { source in
                            Text(source.title(copy: .player)).tag(source)
                        }
                    }
                }
                Button("Save Bond reading") { change() }.disabled((Int(level) ?? -1) < 0 || busy)
                if previous != nil {
                    Button("Forget this reading", role: .destructive) { confirmForget = true }.disabled(busy)
                }
                if let message { Text(message).foregroundStyle(.secondary) }
            }
            .navigationTitle(previous == nil ? String(localized: "Record Bond") : String(localized: "Edit Bond reading"))
            .barStays()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(busy) } }
            .confirmationDialog("Forget this Bond reading?", isPresented: $confirmForget, titleVisibility: .visible) {
                Button("Forget reading", role: .destructive) { change(forget: true) }
            } message: {
                Text("Other saved readings for this Neighbor can still be used in plans.")
            }
        }
    }

    private func change(forget: Bool = false) {
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                if forget, let previous {
                    try await journal.forgetBond(previous, in: scope)
                } else if let value = Int(level) {
                    let stamp = previous?.instant == date ? previous?.observedAt : nil
                    let report = NeighborBondReport(id: previous?.id ?? UUID(), neighbor: previous?.neighbor ?? name,
                                                    bondLevel: value, source: source,
                                                    observedAt: stamp ?? PlanetReading.exportTimestamp(date))
                    try await journal.saveBond(report, replacing: previous, in: scope)
                }
                await onChange()
                dismiss()
            } catch {
                message = PlayerError.message(error, fallback: "Couldn’t save this Bond Level. Check the current entry before trying again.")
            }
        }
    }
}

private struct NeighborCookingView: View {
    @Environment(\.gameNames) private var gameNames
    let visit: NeighborGuide.Visit
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    @State private var choices: [NeighborGuide.CookingAlternative]?
    @State private var learnedOnly = false
    @State private var failure: String?
    @State private var attempt = 0

    var body: some View {
        GuidePage(.neighbors, title: "Cooking for \(visit.neighbor.title(in: gameNames.code))") {
            Text("These are category clues from public guides. The individual gift reaction remains unknown.").font(.footnote)
            Toggle("Learned recipes only", isOn: $learnedOnly)
            if let choices {
                let filtered = choices.filter { !learnedOnly || $0.knowledge == .learned }
                if filtered.isEmpty { Text("No matching alternatives with this recipe evidence.") }
                ForEach(filtered) { choice in
                    NavigationLink {
                        CatalogueRecipeView(recipeID: choice.id, slug: choice.slug, journal: journal, scope: scope, requiresDish: true)
                    } label: {
                        VStack(alignment: .leading) {
                            Text(choice.title).font(.headline)
                            Text(choice.playerReport).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            } else if let failure {
                Text(failure)
                Button("Try again") { attempt += 1 }
            } else { ProgressView("Comparing dishes…") }
            if let hints = visit.hints { GiftClues(hints: hints) }
        }
        .task(id: [String(attempt), gameNames.code]) {
            failure = nil
            do {
                let plan = try await journal.read(scope)
                let book = try await RecipeGuide.shared.dishGuide(language: gameNames.code)
                try Task.checkCancellation()
                choices = visit.cookingAlternatives(in: book, plan: plan)
            } catch { if !Task.isCancelled { failure = PlayerError.message(error, fallback: "Couldn’t complete this Neighbor check. Check the details and try again.") } }
        }
    }
}

/// An explicit public-item shortlist. Comparing a gift never reserves it or edits the player's bag.
private struct NeighborGiftComparisonView: View {
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.gameNames) private var gameNames
    let visit: NeighborGuide.Visit
    let sample: Bool

    private struct Choice: Identifiable {
        let id, name: String
        let icon: URL?
        var example: NeighborGuide.Candidate? = nil
    }

    private struct ComparisonRequest: Hashable {
        let ids: [String]
        let attempt: Int
        let language: String
    }

    @State private var query = ""
    @State private var searchRequest: String?
    @State private var matches: [Choice]?
    @State private var selected: [Choice] = []
    @State private var candidates: [String: NeighborGuide.Candidate] = [:]
    @State private var searchError: String?
    @State private var comparisonError: String?
    @State private var comparing = false
    @State private var attempt = 0

    private var practiceChoices: [Choice] {
        let gifts = visit.gifts.map { gift in
            Choice(id: gift.id, name: gift.title, icon: nil,
                   example: .init(id: gift.id, title: gift.title, reaction: gift.reaction, traits: []))
        }
        let scarf = NeighborGuide.Candidate(id: "sample.comparison-scarf", title: String(localized: "Sample scarf"), reaction: nil,
                                           traits: [String(localized: "Color: Blue"), String(localized: "Material: Natural fibers")])
        return gifts + [Choice(id: scarf.id, name: scarf.title, icon: nil, example: scarf)]
    }

    var body: some View {
        GuideReadingPage(.neighbors, title: "Compare gifts") {
            VStack(alignment: .leading, spacing: 20) {
                GuideHeading("For \(gameNames.name(visit.neighbor.id, fallback: visit.neighbor.title))")
                if sample { Text("Sample planet · fictional gifts and traits").font(.subheadline).foregroundStyle(.secondary) }

                if !selected.isEmpty {
                    GuideHeading("Your comparison")
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 12)], alignment: .leading, spacing: 12) {
                        ForEach(selected) { choice in candidateCard(choice) }
                    }
                    if comparing { ProgressView("Checking catalogue details…") }
                    if let comparisonError {
                        Text(comparisonError).font(.footnote).foregroundStyle(.secondary)
                        Button("Try comparison again") { attempt += 1 }
                    }
                }

                if let hints = visit.hints {
                    GuideHeading("Gift clues")
                    GuidePaper {
                        ForEach(hints.lines(copy: .player), id: \.self) { Text($0).font(.subheadline) }
                        let sources = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading))
                            : AnyLayout(HStackLayout())
                        sources {
                            Link("PetitPlanet.tools", destination: hints.guide)
                            Link("Petit Planet Wiki", destination: hints.wiki)
                        }
                        .font(.footnote)
                    }
                }
                let broaderPreferences = visit.profileFacts.filter {
                    $0.lowercased().hasPrefix("also likes:") || $0.lowercased().hasPrefix("also dislikes:")
                }
                if !broaderPreferences.isEmpty {
                    GuideHeading("Miracle Parade preferences")
                    GuidePaper {
                        ForEach(broaderPreferences, id: \.self) { Text(visit.shown($0)).font(.subheadline) }
                        Text("Individual gift reactions still need confirmation.").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if searchRequest != nil { ProgressView("Searching Miracle Parade…") }
                if let searchError { Text(searchError).foregroundStyle(.secondary) }
                if let choices = sample ? (matches ?? practiceChoices) : matches {
                    GuideHeading(sample ? String(localized: "Try these gifts") : String(localized: "Search results"))
                    if choices.isEmpty { Text("No matching gifts. Try the in-game item name.").foregroundStyle(.secondary) }
                    if !choices.isEmpty {
                        GuidePaper {
                            ForEach(choices) { choice in
                                if choice.id != choices.first?.id { Divider() }
                                let added = selected.contains { $0.id == choice.id }
                                Button {
                                    if !selected.contains(where: { $0.id == choice.id }) { selected.append(choice) }
                                } label: {
                                    HStack(spacing: 12) {
                                        icon(choice)
                                        Text(gameNames.name(choice.id, fallback: choice.name)).foregroundStyle(.primary)
                                        Spacer()
                                        Image(systemName: added ? "checkmark.circle.fill" : "plus.circle")
                                            .accessibilityHidden(true)
                                    }
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(added)
                                .accessibilityLabel(added ? String(localized: "\(gameNames.name(choice.id, fallback: choice.name)), in comparison", locale: PlayerLanguage.locale) : String(localized: "Add \(gameNames.name(choice.id, fallback: choice.name)) to comparison", locale: PlayerLanguage.locale))
                                .accessibilityIdentifier("compare-gift-" + choice.id)
                            }
                        }
                    }
                } else if searchRequest == nil && searchError == nil {
                    Text("Search for an item's public in-game name. Add any gifts you want to compare.")
                        .foregroundStyle(.secondary)
                }
                Text("An unlisted reaction is unknown. Comparing a gift leaves your counts and visit plan as they were.")
                    .font(.footnote).foregroundStyle(.secondary)
                if !sample {
                    Text("Names are matched on this device. Miracle Parade may receive selected public item IDs.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Link("Catalogue details and item pictures from Miracle Parade", destination: URL(string: "https://miracleparade.com/developers")!)
                        .font(.footnote)
                }
            }
            .padding()
            .frame(maxWidth: 780, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .searchable(text: $query, prompt: Text("Gift name"))
        .onSubmit(of: .search) {
            let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if sample {
                matches = practiceChoices.filter { text.isEmpty || $0.name.localizedCaseInsensitiveContains(text) }
            } else if !text.isEmpty {
                searchRequest = text
            }
        }
        .task(id: searchRequest) {
            guard !sample, let request = searchRequest else { return }
            defer { if !Task.isCancelled && searchRequest == request { searchRequest = nil } }
            searchError = nil
            do {
                let results = try await CatalogueReader.shared.searchEntries(request, limit: CatalogueReader.searchLimit, language: gameNames.code)
                try Task.checkCancellation()
                matches = results.filter(\.canLinkBackpack).map { .init(id: $0.id, name: $0.name, icon: $0.iconURL) }
            } catch {
                if !Task.isCancelled { searchError = PlayerError.message(error, fallback: "Couldn’t search for gifts. Try again when you’re online.") }
            }
        }
        .task(id: ComparisonRequest(ids: selected.map(\.id), attempt: attempt, language: gameNames.code)) {
            let choices = selected
            comparisonError = nil
            if choices.isEmpty { candidates = [:]; comparing = false; return }
            if sample {
                candidates = Dictionary(uniqueKeysWithValues: choices.compactMap { choice in choice.example.map { (choice.id, $0) } })
                return
            }
            comparing = true
            defer { if !Task.isCancelled { comparing = false } }
            do {
                let compared = try await NeighborGuide.shared.visit(visit.neighbor.slug, candidateIDs: choices.map(\.id), language: gameNames.code)
                try Task.checkCancellation()
                candidates = Dictionary(uniqueKeysWithValues: compared.candidates.map { ($0.id, $0) })
            } catch {
                if !Task.isCancelled { comparisonError = PlayerError.message(error, fallback: "Couldn’t compare these gifts. Try again with the same choices.") }
            }
        }
    }

    @ViewBuilder private func icon(_ choice: Choice) -> some View {
        if let url = choice.icon {
            AsyncImage(url: url) { phase in
                if let image = phase.image { image.resizable().scaledToFit() }
                else { Color.clear }
            }
            .frame(width: 44, height: 44)
            .accessibilityHidden(true)
        }
    }

    private func candidateCard(_ choice: Choice) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack { icon(choice); Text(gameNames.name(choice.id, fallback: choice.name)).font(.headline); Spacer() }
            if let candidate = candidates[choice.id] {
                Text(candidate.reaction?.reviewTitle ?? String(localized: "Unlisted · reaction unknown"))
                    .font(.subheadline.weight(.semibold))
                ForEach(Array(candidate.traits.enumerated()), id: \.offset) { _, trait in
                    Text(trait).font(.subheadline).foregroundStyle(.secondary)
                }
                if candidate.traits.isEmpty { Text("No item traits available.").font(.footnote).foregroundStyle(.secondary) }
            } else { Text(comparing ? String(localized: "Reading item…") : String(localized: "Details unavailable")).font(.footnote).foregroundStyle(.secondary) }
            Button(role: .destructive) {
                selected.removeAll { $0.id == choice.id }
            } label: {
                Text("Remove").font(.footnote)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Remove \(gameNames.name(choice.id, fallback: choice.name)) from comparison")
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(GuidePagePalette.slip, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

extension NeighborGuide.Reaction {
    var reviewTitle: String {
        switch self {
        case .loved: String(localized: "Loved")
        case .liked: String(localized: "Liked")
        case .disliked: String(localized: "Disliked")
        case .conflicting: String(localized: "Conflicting reports")
        }
    }
}

/// Keep the first suggestion visible even while the full catalogue is loading.
private struct QuickGiftLink: View {
    @Environment(\.gameNames) private var gameNames
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let slug: String?

    var body: some View {
        NavigationLink {
            EasyGiftGuideView(journal: journal, scope: scope, initialNeighbor: slug)
        } label: {
            if let slug, let row = EasyGifts.guide[slug] {
                LabeledContent("First pick for \(EasyGifts.localized(row.names, language: gameNames.code))",
                               value: EasyGifts.localized(row.first.item, language: gameNames.code))
            } else {
                Text("Quick gifts")
            }
        }
    }
}

/// A pocket lookup for a Neighbor the player has just spotted.
struct EasyGiftGuideView: View {
    @Environment(\.gameNames) private var gameNames
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var selected: String?
    @State private var picks: [String: Int] = [:]
    @State private var showsPrep = false
    @State private var noteEditor: String?
    @State private var note: EasyGifts.Note?
    @State private var loadedNoteFor: String?
    @State private var noteError = false

    let journal: PlayGoalJournal
    let scope: PlayGoalScope

    init(journal: PlayGoalJournal = .device, scope: PlayGoalScope = .personal, initialNeighbor: String? = nil) {
        self.journal = journal
        self.scope = scope
        _selected = State(initialValue: initialNeighbor)
    }

    private var rows: [(key: String, value: EasyGifts.Row)] {
        EasyGifts.guide.sorted { left, right in
            name(left.value.names).localizedStandardCompare(name(right.value.names)) == .orderedAscending
        }
    }

    var body: some View {
        GuidePage(.neighbors, title: "Quick gifts") {
            if let selected, let row = EasyGifts.guide[selected] {
                gifts(for: selected, row: row)
                if !picks.isEmpty {
                    Section {
                        Button("Review gift prep") { showsPrep = true }
                            .accessibilityIdentifier("quick-gift-prep")
                    }
                }
            } else if rows.isEmpty {
                Section { Text("The offline gift guide is unavailable.") }
            } else {
                GuideSection("Choose a Neighbor") { roster }
            }
        }
        // Open each Neighbor at the first pick. Keep the chosen prep and the switcher outside the list.
        .id(selected)
        .toolbar {
            if selected != nil {
                ToolbarItem(placement: .primaryAction) { switchNeighbor }
            }
        }
        .task(id: selected) { await loadNote() }
        .onReceive(NotificationCenter.default.publisher(for: PlayGoalJournal.planRestored)) { notice in
            guard notice.object as? PlayGoalScope == scope else { return }
            Task { await loadNote() }
        }
        .sheet(isPresented: $showsPrep) { prep }
        .sheet(isPresented: Binding(get: { noteEditor != nil }, set: { if !$0 { noteEditor = nil } })) {
            if let slug = noteEditor, let row = EasyGifts.guide[slug] {
                QuickGiftNoteEditor(journal: journal, scope: scope, slug: slug, neighbor: name(row.names), previous: note) {
                    if selected == slug { note = $0 }
                }
            }
        }
    }

    private var roster: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 220 : 86), spacing: 8)], spacing: 8) {
            ForEach(rows, id: \.key) { slug, row in
                Button {
                    selected = slug
                } label: {
                    Text(name(row.names)).frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("quick-gift-neighbor-\(slug)")
            }
        }
    }

    private var switchNeighbor: some View {
        Menu {
            ForEach(rows, id: \.key) { slug, row in
                Button {
                    selected = slug
                } label: {
                    if selected == slug {
                        Label(name(row.names), systemImage: "checkmark")
                    } else {
                        Text(name(row.names))
                    }
                }
                .accessibilityIdentifier("quick-gift-switch-\(slug)")
            }
        } label: {
            Text("Switch Neighbor")
        }
        .accessibilityIdentifier("quick-gift-switch-neighbor")
    }

    @ViewBuilder
    private func gifts(for slug: String, row: EasyGifts.Row) -> some View {
        Section {
            GuideAnswer(name(row.first.item)) {
                details(row.first)
            }
            .accessibilityIdentifier("quick-gift-first-item")
            prepButton(slug: slug, index: 0)
        } header: {
            GuideHeading(String(localized: "First pick for \(name(row.names))"), figures: true)
        }

        personalNote(for: slug)

        if !row.alternatives.isEmpty {
            GuideSection("Other gifts") {
                ForEach(Array(row.alternatives.enumerated()), id: \.offset) { index, choice in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(name(choice.item)).font(.headline)
                            .accessibilityIdentifier("quick-gift-alternative-\(index)")
                        details(choice)
                        prepButton(slug: slug, index: index + 1)
                    }
                    .font(.subheadline)
                }
            }
        }

        let sources = Set(([row.first] + row.alternatives).flatMap { $0.sources ?? [] }).sorted()
        Section {
            if !sources.isEmpty {
                DisclosureGroup("Gift sources") {
                    ForEach(sources, id: \.self) { source in
                        if let url = URL(string: source), url.scheme == "https", let host = url.host {
                            Link(host, destination: url)
                        }
                    }
                }
            }
        } footer: {
            Text("Check your bag, unlocks and gift availability in the game.")
        }
    }

    private func personalNote(for slug: String) -> some View {
        GuideSection("My note") {
            Text(scope.role.map { String(localized: "Planet \($0.uid) · \($0.serverTitle)") }
                 ?? String(localized: "My device plan"))
                .font(.footnote).foregroundStyle(.secondary)
                .accessibilityIdentifier("quick-gift-note-scope")
            if loadedNoteFor == slug {
                if noteError {
                    Text("Couldn’t open this note.")
                    Button("Try again") { Task { await loadNote() } }
                } else {
                    if let note {
                        Text(note.text)
                            .accessibilityIdentifier("quick-gift-note")
                        Text(note.displayDate)
                            .font(.footnote).foregroundStyle(.secondary)
                            .accessibilityIdentifier("quick-gift-note-date")
                    }
                    Button(note == nil ? String(localized: "Add a dated note") : String(localized: "Edit note")) {
                        noteEditor = slug
                    }
                    .accessibilityIdentifier("quick-gift-edit-note")
                }
            }
        }
    }

    private func loadNote() async {
        guard let slug = selected else { return }
        do {
            let saved = try await journal.read(scope).quickGiftNote(for: slug)
            guard !Task.isCancelled, selected == slug else { return }
            note = saved
            noteError = false
        } catch {
            guard !Task.isCancelled, selected == slug else { return }
            note = nil
            noteError = true
        }
        loadedNoteFor = slug
    }

    private func details(_ choice: EasyGifts.Choice) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(choice.evidenceLabel).font(.footnote.weight(.semibold))
            Text(prose(choice.how))
            Text(prose(choice.why))
            if let saleValue = choice.saleValue {
                let money = GameMoney.name("Dough", language: gameNames.code)
                Text("Normal sale value: \(saleValue) \(money)").font(.footnote)
            }
        }
    }

    private func prepButton(slug: String, index: Int) -> some View {
        let picked = picks[slug] == index
        return Button {
            picks[slug] = picked ? nil : index
        } label: {
            if picked {
                Text("Remove from gift prep")
            } else if picks[slug] != nil {
                Text("Use this instead for prep")
            } else {
                Text("Choose for gift prep")
            }
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("quick-gift-pick-\(index)")
    }

    private var prep: some View {
        let chosen = rows.compactMap { slug, row -> (neighbor: String, gift: EasyGifts.Choice)? in
            guard let index = picks[slug] else { return nil }
            return (name(row.names), ([row.first] + row.alternatives)[index])
        }
        let batches = EasyGifts.batches(for: chosen)
        return NavigationStack {
            List {
                ForEach(Array(batches.enumerated()), id: \.offset) { _, batch in
                    Section {
                        Text(AdviceLanguage.player.names(batch.recipients)).font(.headline)
                        // Cooking requirements already name the appliance. A card alone doesn't name the workbench.
                        if let station = batch.choice.station, station == .bench || batch.choice.unlock == nil {
                            Text(stationName(station))
                        }
                        if let unlock = batch.choice.unlock { Text(prose(unlock)) }
                        ForEach(Array(batch.inputs.enumerated()), id: \.offset) { _, input in
                            Text("\(input.quantity) × \(name(input.item))")
                        }
                        if batch.inputs.isEmpty { Text(prose(batch.choice.how)) }
                    } header: {
                        Text("\(batch.count) × \(name(batch.choice.item))")
                    }
                }
                Section {
                    ForEach(rows.filter { picks[$0.key] != nil }, id: \.key) { slug, row in
                        Button(role: .destructive) {
                            picks[slug] = nil
                            if picks.isEmpty { showsPrep = false }
                        } label: {
                            Text("Remove \(name(row.names)) from prep")
                        }
                    }
                } footer: {
                    Text("This list adds up your choices for this visit. Check your supplies and unlocks in the game.")
                }
            }
            .navigationTitle("Gift prep")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showsPrep = false }
                }
            }
        }
    }

    private func stationName(_ station: EasyGifts.Station) -> LocalizedStringKey {
        switch station {
        case .pot: "Cooking pot"
        case .oven: "Oven"
        case .bench: "Workbench"
        }
    }

    private func name(_ text: [String: String]) -> String {
        EasyGifts.localized(text, language: gameNames.code)
    }

    private func prose(_ text: [String: String]) -> String {
        EasyGifts.localized(text, language: GameLanguage.preferred([PlayerLanguage.identifier]).rawValue)
    }
}

extension EasyGifts.Choice {
    /// Describe the evidence without treating a category preference as an individual item listing.
    var evidenceLabel: String {
        switch (basis, reaction) {
        case (.exact, .loved): String(localized: "Listed favorite")
        case (.exact, .liked): String(localized: "Listed as liked")
        case (.category, _): String(localized: "Category preference")
        default: String(localized: "Community tip")
        }
    }
}

private struct QuickGiftNoteEditor: View {
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let slug: String
    let neighbor: String
    let previous: EasyGifts.Note?
    let changed: (EasyGifts.Note?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var words: String
    @State private var date: Date
    @State private var busy = false
    @State private var problem: String?
    @State private var confirmsRemoval = false
    private let zone: TimeZone

    init(journal: PlayGoalJournal, scope: PlayGoalScope, slug: String, neighbor: String,
         previous: EasyGifts.Note?, changed: @escaping (EasyGifts.Note?) -> Void) {
        self.journal = journal
        self.scope = scope
        self.slug = slug
        self.neighbor = neighbor
        self.previous = previous
        self.changed = changed
        _words = State(initialValue: previous?.text ?? "")
        _date = State(initialValue: previous?.date.earliest ?? .now)
        if case .day(_, let identifier) = previous?.date {
            zone = TimeZone(identifier: identifier) ?? .current
        } else {
            zone = .current
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("What did they mention?", text: $words, axis: .vertical)
                        .accessibilityIdentifier("quick-gift-note-field")
                    DatePicker("Note date", selection: $date, in: ...Date.now, displayedComponents: .date)
                        .environment(\.timeZone, zone)
                } footer: {
                    Text("Saved to this plan. A private play plan backup includes this note.")
                }
                if previous != nil {
                    Button("Remove note", role: .destructive) { confirmsRemoval = true }
                }
                if let problem { Text(problem) }
            }
            .disabled(busy)
            .navigationTitle(String(localized: "Note for \(neighbor)"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(busy) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save(words) } }
                        .disabled(busy || !(1...ReportedVisit.noteLimit).contains(words.trimmingCharacters(in: .whitespacesAndNewlines).count))
                        .accessibilityIdentifier("quick-gift-save-note")
                }
            }
            .interactiveDismissDisabled(busy)
            .confirmationDialog("Remove this note?", isPresented: $confirmsRemoval, titleVisibility: .visible) {
                Button("Remove note", role: .destructive) { Task { await save(nil) } }
            }
        }
    }

    private func save(_ text: String?) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            changed(try await journal.setQuickGiftNote(text, on: date, zone: zone, for: slug, replacing: previous, in: scope))
            dismiss()
        } catch {
            problem = PlayerError.message(error, fallback: "Couldn’t save this note. Close and reopen it to try again.")
        }
    }
}
