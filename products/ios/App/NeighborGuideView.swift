import PlanetCore
import SwiftUI

struct NeighborGuideView: View {
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    @State private var draft: String
    @State private var query = ""
    @State private var request: UUID?
    @State private var matches: [NeighborGuide.Neighbor] = []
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
            Section {
                TextField("Neighbor name", text: $draft).submitLabel(.search).onSubmit(search)
                Button("Find Neighbor", action: search).disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } footer: {
                Text("Search public gift preferences and birthdays in the Miracle Parade catalogue. Search terms go to Miracle Parade.")
            }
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
    @State private var date: Date?
    @State private var guide: NeighborGuide.BirthdayCalendar?
    @State private var plan: PlayGoals?
    @State private var failure: String?
    @State private var attempt = 0

    var body: some View {
        List {
            Section {
                DatePicker("In-game date", selection: Binding(get: { date ?? (sample ? card.observedAt : .now) },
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
                let week = guide.week(starting: date ?? (sample ? card.observedAt : .now), roster: roster, plan: plan)
                Section {
                    if week.occasions.isEmpty { Text("No confirmed birthdays in this week.") }
                    ForEach(week.occasions) { day in
                        let title = day.date + " · " + day.neighbor.title
                        if sample { Text(title) }
                        else {
                            NavigationLink(title) {
                                NeighborGiftView(neighbor: day.neighbor, journal: journal, scope: scope, sample: sample)
                            }
                        }
                        if let gift = day.gift { Text(gift.packingNote).foregroundStyle(.secondary) }
                    }
                } header: { Text("Seven days from this date") } footer: {
                    Text("\(card.source) · \(card.observedAt.formatted())\nCheck presence and gift availability in game.")
                }
                if !week.gaps.isEmpty {
                    Section("Couldn’t confirm") {
                        ForEach(week.gaps, id: \.self) { Text($0) }
                    }
                }
            } else { ProgressView("Opening birthdays…") }
        }
        .navigationTitle("Resident birthdays")
        .task(id: attempt) {
            failure = nil
            do {
                plan = try await journal.read(scope)
                guard guide == nil else { return }
                if sample {
                    guard let file = Bundle.main.url(forResource: "sample-birthdays", withExtension: "json") else {
                        throw CocoaError(.fileNoSuchFile)
                    }
                    guide = try JSONDecoder().decode(NeighborGuide.BirthdayCalendar.self, from: Data(contentsOf: file))
                } else { guide = try await NeighborGuide.shared.birthdays() }
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }
}

private struct NeighborGiftView: View {
    let neighbor: NeighborGuide.Neighbor
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    @State private var selectedGift: String?
    @State private var saving = false
    @State private var saveNotice: String?
    @State private var visit: NeighborGuide.Visit?
    @State private var failure: String?
    @State private var attempt = 0

    var body: some View {
        List {
            if let visit {
                if let birthday = visit.birthday { LabeledContent("Birthday (month-day)", value: birthday) }
                if !visit.gifts.isEmpty {
                    Section {
                        Picker("Gift to bring", selection: $selectedGift) {
                            Text("Choose a gift").tag(nil as String?)
                            ForEach(visit.gifts) { gift in
                                Text("\(gift.title) · \(gift.reaction.rawValue)").tag(Optional(gift.id))
                            }
                        }.onChange(of: selectedGift) { _ in saveNotice = nil }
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
                        Text(sample ? "The sample keeps visits while this planet is open." :
                             "Saving another gift changes what you’ll bring on the open visit.")
                    }
                }
                if visit.gifts.isEmpty { Text("No gift preferences are listed for this Neighbor.") }
                ForEach(NeighborGuide.Reaction.allCases, id: \.self) { reaction in
                    let gifts = visit.gifts.filter { $0.reaction == reaction }
                    if !gifts.isEmpty {
                        Section(reaction.rawValue) { ForEach(gifts) { gift in Text(gift.title) } }
                    }
                }
                if visit.namesUnavailable { Text("Some names are unavailable. Their catalogue IDs are shown.").font(.footnote) }
                Section {
                    Link("View on Miracle Parade", destination: visit.source)
                } footer: { Text("An unlisted gift has an unknown reaction. Check your bag and today’s gift availability.") }
            } else if let failure {
                Text(failure)
                Button("Try again") { attempt += 1 }
            } else { ProgressView("Reading gift preferences…") }
        }
        .navigationTitle(neighbor.title)
        .task(id: attempt) {
            failure = nil
            do { visit = try await NeighborGuide.shared.visit(neighbor.slug) }
            catch { if !Task.isCancelled { failure = error.localizedDescription } }
        }
    }
}
