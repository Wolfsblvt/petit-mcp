import PlanetCore
import SwiftUI

private func sampleCalendar() throws -> Data {
    guard let file = Bundle.main.url(forResource: "sample-birthdays", withExtension: "json") else {
        throw CocoaError(.fileNoSuchFile)
    }
    return try Data(contentsOf: file)
}

private struct GiftClues: View {
    let hints: NeighborGuide.Hints

    var body: some View {
        Section("Gift clues") {
            ForEach(hints.lines, id: \.self) { line in Text(line) }
            Link("PetitPlanet.tools", destination: hints.guide)
            Link("Petit Planet Wiki", destination: hints.wiki)
        }
    }
}

struct NeighborGuideView: View {
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    @State private var draft: String
    @State private var query = ""
    @State private var request: UUID?
    @State private var matches: [NeighborGuide.Neighbor] = []
    @State private var examples: [NeighborGuide.Visit] = []
    @State private var loading = false
    @State private var notice: String?

    init(journal: PlayGoalJournal = .device, scope: PlayGoalScope = .personal, sample: Bool = false,
         initialName: String = "") {
        self.journal = journal
        self.scope = scope
        self.sample = sample
        _draft = State(initialValue: initialName)
    }

    var body: some View {
        List {
            if !examples.isEmpty {
                Section {
                    ForEach(examples, id: \.neighbor.id) { example in
                        NavigationLink("Try a gift for " + example.neighbor.title) {
                            NeighborGiftView(neighbor: example.neighbor, journal: journal, scope: scope,
                                             sample: true, initialVisit: example)
                        }
                    }
                } header: { Text("Sample planet") } footer: {
                    Text("Practice offline with fictional gifts. Both friends like Wheat from the sample recipes.")
                }
            }
            Section {
                TextField("Neighbor name", text: $draft).submitLabel(.search).onSubmit(search)
                Button("Find Neighbor", action: search).disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } footer: {
                Text("Gift clues for covered names are on this device. Find Neighbor searches Miracle Parade for individual gifts and birthdays.")
            }
            if !sample, let hints = NeighborGuide.giftHints(for: draft) { GiftClues(hints: hints) }
            if loading { ProgressView("Finding Neighbors…") }
            if let notice { Text(notice).foregroundStyle(.secondary) }
            if !matches.isEmpty {
                Section("Matches for “\(query)”") {
                    ForEach(matches) { neighbor in
                        NavigationLink(neighbor.title) {
                            NeighborGiftView(neighbor: neighbor, journal: journal, scope: scope, sample: sample)
                        }
                    }
                }
            }
        }
        .navigationTitle("Neighbor gift guide")
        .task {
            guard sample, examples.isEmpty else { return }
            do { examples = try NeighborGuide.sampleVisits(from: sampleCalendar()) }
            catch { notice = "Couldn’t open the sample gifts." }
        }
        .task(id: request) {
            guard request != nil else { return }
            do {
                let result = try await NeighborGuide.shared.search(query)
                try Task.checkCancellation()
                matches = result
                if matches.isEmpty { notice = "No matching Neighbors. Try another name." }
            } catch {
                guard !Task.isCancelled else { return }
                notice = error.localizedDescription
            }
            loading = false
        }
    }

    private func search() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        query = text
        matches = []
        notice = nil
        loading = true
        request = UUID()
    }
}

struct ResidentBirthdayView: View {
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
        .navigationTitle("Resident birthdays")
        .task(id: attempt) {
            failure = nil
            do {
                let latest = try await journal.read(scope)
                if let plan, plan != latest { changed(latest) }
                plan = latest
                guard guide == nil else { return }
                if sample {
                    let data = try sampleCalendar()
                    examples = try NeighborGuide.sampleVisits(from: data)
                    guide = try JSONDecoder().decode(NeighborGuide.BirthdayCalendar.self, from: data)
                } else { guide = try await NeighborGuide.shared.birthdays() }
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }

    private func calendarList(at now: Date) -> some View {
        // Start the practice week on the sample resident's birthday in every time zone.
        let start = date ?? (sample ? NeighborGuide.BirthdayCalendar.gameDate("2026-01-05") ?? card.observedAt : now)
        return List {
            Section {
                DatePicker("In-game date", selection: Binding(get: { start },
                                                            set: { date = $0 }), displayedComponents: .date)
                    .environment(\.calendar, Calendar(identifier: .gregorian))
            } footer: {
                Text(sample ? "Practice with fictional birthdays from the sample planet." :
                        "Uses the public English calendar from Miracle Parade. Your roster stays on this device.")
            }
            if let failure {
                Text(failure)
                Button("Try again") { attempt += 1 }
            } else if let guide, let plan, let roster = card.roster {
                let week = guide.week(starting: start, roster: roster, plan: plan, now: now)
                Section {
                    if let next = week.nextVisit {
                        Text("Birthday stop · \(next.neighbor.title)").font(.headline)
                    }
                    if week.occasions.isEmpty { Text("No confirmed birthdays in this week.") }
                    ForEach(week.occasions) { day in
                        let title = day.date + " · " + day.neighbor.title
                        let example = examples.first { $0.neighbor.id == day.id }
                        if !sample || example != nil {
                            NavigationLink(title) {
                                NeighborGiftView(neighbor: day.neighbor, journal: journal, scope: scope,
                                                 sample: sample, initialVisit: example)
                            }
                        } else { Text(title) }
                        if let gift = day.gift { Text(gift.packingNote).foregroundStyle(.secondary) }
                        if let stop = day.visit {
                            if stop.visitedToday { Text("Visited today").foregroundStyle(.secondary) }
                            NeighborVisitButton(stop: stop, journal: journal, scope: scope, saving: $saving) { updated in
                                self.plan = updated
                                changed(updated)
                            }
                        }
                    }
                } header: { Text("Seven days from this date") } footer: {
                    Text("\(card.source) · \(card.observedAt.formatted())\nCheck presence and gift availability in game.")
                    if week.occasions.contains(where: { $0.visit != nil }) {
                        Text("Visits follow today on this device. Marking a visit leaves gift plans open.")
                    }
                }
                let gifts = week.giftGoalIDs
                if let first = gifts.first {
                    Section {
                        Text(plan.packRecipes([], giftGoals: gifts).nextAction)
                        NavigationLink("Check birthday gifts in my bag") {
                            RecipeBagView(goalID: first, journal: journal, scope: scope, sample: sample,
                                          countsChanged: { updated in
                                              self.plan = updated
                                              changed(updated)
                                          }, include: Array(gifts.dropFirst()))
                        }
                        .disabled(saving)
                    } header: { Text("Pack for the week") } footer: {
                        Text("Counts one gift per open birthday plan in date order. Visits don’t confirm delivery. Your counts stay unchanged.")
                    }
                }
                if !week.gaps.isEmpty {
                    Section("Couldn’t confirm") {
                        ForEach(week.gaps, id: \.self) { Text($0) }
                    }
                }
            } else { ProgressView("Opening birthdays…") }
        }
    }
}

struct NeighborGiftView: View {
    let neighbor: NeighborGuide.Neighbor
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    var initialVisit: NeighborGuide.Visit?
    @State private var selectedGift: String?
    @State private var saving = false
    @State private var saveNotice: String?
    @State private var visit: NeighborGuide.Visit?
    @State private var favorites: [NeighborGuide.Favorite] = []
    @State private var counting: NeighborGuide.Favorite?
    @State private var bagUnavailable = false
    @State private var failure: String?
    @State private var attempt = 0

    var body: some View {
        List {
            if let visit {
                if let birthday = visit.birthday { LabeledContent("Birthday (month-day)", value: birthday) }
                if !visit.gifts.isEmpty {
                    Section {
                        if let choice = favorites.first(where: \.canSuggest) {
                            Button("Choose \(choice.gift.title) · \(choice.gift.reaction.rawValue)") {
                                selectedGift = choice.id
                            }
                            Text(choice.detail(localTime: true)).font(.footnote)
                        } else if bagUnavailable {
                            Text("Couldn’t read this planet’s bag. Check your counts in game.").font(.footnote)
                        } else if !favorites.isEmpty {
                            Text("No spare favorite confirmed. Check the counts below or choose a gift yourself.").font(.footnote)
                        }
                        Picker("Gift to bring", selection: $selectedGift) {
                            Text("Choose a gift").tag(nil as String?)
                            ForEach(visit.gifts) { gift in
                                Text("\(gift.title) · \(gift.reaction.rawValue)").tag(Optional(gift.id))
                            }
                        }
                        .accessibilityIdentifier("gift-choice")
                        .onChange(of: selectedGift) { _ in saveNotice = nil }
                        Button("Save gift visit") {
                            guard let selectedGift else { return }
                            saving = true
                            Task { @MainActor in
                                defer { saving = false }
                                do {
                                    let goal = try await journal.planGiftVisit(visit, giftID: selectedGift, in: scope)
                                    saveNotice = goal.giftVisit.map { "Saved for this visit: " + $0.giftName }
                                } catch PlayGoalJournal.InputError.ambiguousGoal {
                                    saveNotice = "Several visits to this Neighbor are open. Finish the earlier visit first."
                                } catch { saveNotice = "Couldn’t save the visit. Try again." }
                            }
                        }.disabled(selectedGift == nil || saving)
                        if let saveNotice { Text(saveNotice).font(.footnote) }
                        NavigationLink(scope.role == nil ? "Open My play plan" : "Open this planet’s plan") {
                            PlayPlanView(journal: journal, scope: scope, sample: sample)
                        }
                    } header: { Text("Plan a visit") } footer: {
                        if !favorites.isEmpty {
                            Text("Suggestions allow for other open gifts and one craft per open recipe with known ingredients. Check grades and larger batches in game.")
                        }
                        Text(sample ? "The sample keeps visits while this planet is open." :
                             "Saving another gift changes what you’ll bring on the open visit.")
                    }
                }
                if visit.gifts.isEmpty { Text("No individual gifts are listed for this Neighbor.") }
                if let hints = visit.hints { GiftClues(hints: hints) }
                ForEach(NeighborGuide.Reaction.allCases, id: \.self) { reaction in
                    let gifts = visit.gifts.filter { $0.reaction == reaction }
                    if !gifts.isEmpty {
                        Section(reaction.rawValue) {
                            ForEach(gifts) { gift in
                                if let choice = favorites.first(where: { $0.id == gift.id }), choice.canCount {
                                    Button { counting = choice } label: {
                                        VStack(alignment: .leading, spacing: 4) {
                                            LabeledContent(gift.title, value: choice.count == nil ? "Count" : "Update count")
                                            Text(choice.detail(localTime: true)).font(.footnote).foregroundStyle(.secondary)
                                        }
                                    }
                                    .accessibilityIdentifier("favorite-" + gift.id)
                                } else {
                                    Text(gift.title)
                                    if let choice = favorites.first(where: { $0.id == gift.id }) {
                                        Text(choice.detail()).font(.footnote).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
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
            } else { ProgressView("Reading gift preferences…") }
        }
        .navigationTitle(neighbor.title)
        .sheet(item: $counting, onDismiss: { attempt += 1 }) { choice in
            IngredientCountSheet(name: choice.gift.title, record: choice.count, sample: sample) { quantity, takenAt in
                let updated = try await journal.countFavorite(choice, quantity: quantity, in: scope, screenshotTakenAt: takenAt)
                if let visit { favorites = visit.favorites(in: updated) }
            }
        }
        .task(id: attempt) {
            failure = nil
            do {
                if let initialVisit { visit = initialVisit }
                else if visit == nil { visit = try await NeighborGuide.shared.visit(neighbor.slug) }
                if let visit, scope.role != nil {
                    do {
                        favorites = visit.favorites(in: try await journal.read(scope))
                        bagUnavailable = false
                    } catch {
                        favorites = []
                        bagUnavailable = true
                    }
                }
            } catch { if !Task.isCancelled { failure = error.localizedDescription } }
        }
    }
}
