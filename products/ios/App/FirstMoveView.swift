import PlanetCore
import PlanetTools
import SwiftUI

/// Freeze the visit the player opened, excluding estimates for goals already finished or removed.
struct VisitQuestion {
    let minutes: Int?
    let collectionFocus: CollectionFocus?
    let skipped: [String]
    let firstGoalID: String?
    let estimates: [String: Int]
    let summary: String

    init(plan: PlayGoals, minutes: Int?, skipping ids: Set<UUID>, estimates: [UUID: Int],
         firstGoalID: UUID?, collectionFocus: CollectionFocus?) {
        self.minutes = minutes ?? plan.minutes
        self.collectionFocus = collectionFocus
        let open = plan.goals.filter { !$0.completed }
        let deferred = open.filter { ids.contains($0.id) }
        skipped = deferred.map { $0.id.uuidString }
        var times: [String: Int] = [:]
        var lines: [String] = []
        let preferred = open.first { $0.id == firstGoalID && !ids.contains($0.id) }
        self.firstGoalID = preferred?.id.uuidString
        if let preferred { lines.append("Try “\(preferred.title)” first if it fits.") }
        if let collectionFocus {
            lines.append(collectionFocus == .leastComplete
                         ? "Try my least explored Omnidex category this visit."
                         : "Try the Omnidex category closest to finishing this visit.")
        }
        if !deferred.isEmpty { lines.append("Skip for this visit: " + deferred.map(\.title).joined(separator: ", ")) }
        for goal in open where !ids.contains(goal.id) {
            if let time = estimates[goal.id] {
                times[goal.id.uuidString] = time
                lines.append("Allow \(time) min for “\(goal.title)” this visit.")
            }
        }
        self.estimates = times
        summary = lines.joined(separator: "\n")
    }

    var draft: String {
        let time = minutes.map { " I have \($0) minutes." } ?? ""
        return "What should I do first?\(time)" + (summary.isEmpty ? "" : "\n" + summary)
    }
}

struct FirstMoveView: View {
    struct Planet: Hashable {
        let origin: DeviceJournal.Origin
        let role: PlanetReading.Role

        var title: String {
            let source = origin == .planetCard ? "Planet Card" : "Files"
            return "Planet \(role.uid) · \(role.server) · \(source)"
        }
    }

    let files: DeviceJournal
    let cards: DeviceJournal
    private let planets: [Planet]
    @State private var planet: Planet?
    @State private var visitMinutes = ""
    @FocusState private var editingMinutes: Bool

    init(files: DeviceJournal, cards: DeviceJournal, planets: [Planet], initial: Planet?, minutes: String = "") {
        self.files = files
        self.cards = cards
        self.planets = planets
        _planet = State(initialValue: initial)
        _visitMinutes = State(initialValue: minutes)
    }

    var body: some View {
        FirstMoveDetails(journal: planet?.origin == .planetCard ? cards : files,
                         role: planet?.role, visitMinutes: $visitMinutes) {
            Section {
                if !planets.isEmpty {
                    Picker("Plan", selection: $planet) {
                        Text("My device plan").tag(nil as Planet?)
                        ForEach(planets, id: \.self) { choice in
                            Text(choice.title).tag(Optional(choice))
                        }
                    }
                }
                TextField("Minutes for this visit", text: $visitMinutes)
                    .keyboardType(.numberPad).focused($editingMinutes)
            } footer: {
                Text("Leave the time empty to use this plan’s saved budget.")
            }
        }
        .id(planet)
        .navigationTitle("First move")
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { editingMinutes = false }
            }
        }
    }
}

private struct FirstMoveDetails<Controls: View>: View {
    let journal: DeviceJournal
    let role: PlanetReading.Role?
    @Binding var visitMinutes: String
    @ViewBuilder let controls: () -> Controls
    private struct Visit {
        let scope: PlayGoalScope
        let readings: [PlanetReading]
        let progress: OmnidexProgress?
        var plan: PlayGoals
        var rosterCard: PlanetReading? { readings.first { $0.roster != nil } }
    }

    @State private var saved: Visit?
    @State private var visitFocus: CollectionFocus?
    @State private var skipped: Set<UUID> = []
    @State private var firstGoalID: UUID?
    @State private var choosingFirst = false
    @State private var estimates: [UUID: Int] = [:]
    @State private var estimating: PlayGoal?
    @State private var duration = ""
    @State private var editing: PlayGoal?
    @State private var finished: (goal: PlayGoal, before: String, after: String)?
    @State private var updating = false
    @State private var changeFailed = false
    @State private var shop: HomeShopReading?
    @State private var shopFailed = false
    @State private var failed = false
    @State private var attempt = 0

    @ViewBuilder private func priceTargets(_ saved: Visit, at now: Date, lead: String?) -> some View {
        if saved.scope == .personal, let shop, let end = shop.endsAt {
            let hits = saved.plan.watches.compactMap { watch -> (PriceWatch, MarketAdvice)? in
                let result = watch.evaluate(shop, at: now)
                return result.reached ? (watch, result.advice) : nil
            }
            if !hits.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    if let lead { Text(lead).font(.headline) }
                    ForEach(hits, id: \.0.id) { watch, advice in
                        Text(watch.label).font(.headline)
                        MarketAdviceView(advice: advice)
                    }
                    Text("Period ends " + end.formatted()).font(.subheadline)
                    Text("Shop observed " + shop.observedAt.formatted()).font(.footnote)
                    Text("Check the bid in game. This shop has no planet ID.").font(.footnote)
                }
            }
        }
    }

    private func tryEstimate(_ goal: PlayGoal) -> some View {
        Button {
            duration = ""
            estimating = goal
        } label: {
            if let minutes = estimates[goal.id] {
                Text("This visit only · \(minutes) min")
            } else {
                Text("Try a different time")
            }
        }
        .accessibilityValue(goal.title)
        .disabled(updating)
    }

    @ViewBuilder private func firstChoice(in visit: PlayGoals, agenda: PlayAgenda) -> some View {
        let open = visit.goals.filter { !$0.completed }
        let preferred = open.first { $0.id == firstGoalID }
        if open.count > 1 || preferred != nil {
            DisclosureGroup(isExpanded: $choosingFirst) {
                if preferred != nil {
                    Button("Use usual goal order") {
                        firstGoalID = nil
                        choosingFirst = false
                    }
                }
                ForEach(open) { goal in
                    let label = goal.title + (goal.minutes.map { " · \($0) min" } ?? "")
                    let preview = visit.firstChoicePreview(goal.id, in: agenda)
                    Button {
                        firstGoalID = goal.id
                        choosingFirst = false
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(label)
                            if let preview { Text(preview).font(.footnote).foregroundStyle(.secondary) }
                        }
                        .multilineTextAlignment(.leading)
                    }
                    .accessibilityLabel(label)
                    .accessibilityValue(preview ?? "")
                    .disabled(skipped.contains(goal.id))
                }
            } label: {
                Text(preferred.map { "First choice · " + $0.title } ?? "Choose a first goal")
                    .accessibilityHint("Reorders goals for this visit only. Your saved priorities stay the same.")
            }
            .disabled(updating)
            if let notice = agenda.firstChoiceNotice(firstGoalID) {
                Text(notice).font(.footnote)
            }
        }
    }

    @ViewBuilder private func collectionChoice(in saved: Visit) -> some View {
        let usual = saved.plan.collectionFocus ?? .nearestFinish
        if visitFocus != nil {
            Button("Use usual focus · " + usual.title) { visitFocus = nil }
                .disabled(updating)
        } else if let other = saved.progress?.alternative(to: usual) {
            Button("Try \(other.focus.title.lowercased()) · \(other.visit.category.capitalized)") {
                visitFocus = other.focus
            }
            .disabled(updating)
            Text("Changes this visit only.").font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func suggestions(at now: Date, visit: PlayGoals?, agenda: PlayAgenda?) -> some View {
        Section("This visit") {
            if let saved {
                if visitMinutes == "0" {
                    Text("That’s all the time planned. Enter more minutes to keep playing.")
                } else if let visit, let agenda {
                    firstChoice(in: visit, agenda: agenda)
                    let lead = shop?.watchLead(at: now, minutes: Int(visitMinutes) ?? saved.plan.minutes, agenda: agenda)
                    if let lead { priceTargets(saved, at: now, lead: lead) }
                    let focus = visitFocus ?? saved.plan.collectionFocus ?? .nearestFinish
                    let suggestion = saved.progress?.unfinished(focus).first
                    let advice = LocalPlanetSession.firstMoves(plan: saved.plan, agenda: agenda,
                                                               visit: suggestion, focus: focus,
                                                               rosterCard: saved.rosterCard,
                                                               interactiveRows: true)
                    let firstPackingID = agenda.packingGoals.first?.id
                    ForEach(Array(advice.prefix(agenda.selected.count).enumerated()), id: \.offset) { index, line in
                        Text(line).font(index == 0 ? .headline : .body).textSelection(.enabled)
                        if agenda.selected[index].id == firstPackingID {
                            RecipeIngredientLink(agenda: agenda, journal: .device, scope: saved.scope, sample: false) { updated in
                                self.saved?.plan = updated
                            }
                        }
                        if index == 0, let goal = agenda.selected.first {
                            let remaining = (Int(visitMinutes) ?? saved.plan.minutes).map { $0 - (goal.minutes ?? 0) }
                            Button(finishLabel(remaining)) {
                                change(goal, completed: true, minutes: remaining.map(String.init) ?? visitMinutes)
                            }
                            .accessibilityIdentifier("finish-first-goal")
                            .disabled(updating)
                        }
                        tryEstimate(agenda.selected[index])
                        Button("Skip goal for now") { skipped.insert(agenda.selected[index].id) }
                            .accessibilityValue(agenda.selected[index].title)
                            .accessibilityHint("Leaves this goal open and frees its time and packed items for this visit.")
                            .disabled(updating)
                    }
                    if let checklist = saved.plan.checklist {
                        ChecklistMove(journal: .device, scope: saved.scope, checklist: checklist, sample: false) {
                            self.saved?.plan = $0
                        }
                        .id(checklist.savedAt)
                        .disabled(updating)
                    }
                    let wanted = saved.plan.nextWanted(for: suggestion)
                    let leading = agenda.selected.isEmpty && saved.plan.checklist?.open.first == nil
                    if saved.scope.role != nil {
                        WantedMove(focus: suggestion, plan: saved.plan, journal: .device, scope: saved.scope,
                                   sample: false, leading: leading) {
                            self.saved?.plan = $0
                        }
                        .disabled(updating)
                    }
                    ForEach(Array(advice.enumerated().dropFirst(agenda.selected.count)), id: \.offset) { index, line in
                        Text(line).font(index == 0 && leading && wanted == nil ? .headline : .body)
                            .textSelection(.enabled)
                    }
                    if let suggestion {
                        CollectionVisitLink(categoryName: suggestion.category, journal: .device, scope: saved.scope, sample: false)
                    }
                    if let card = saved.rosterCard, card.roster?.names.isEmpty == false {
                        NeighborVisitMove(card: card, plan: saved.plan, journal: .device, scope: saved.scope) {
                            self.saved?.plan = $0
                        }
                        .disabled(updating)
                    }
                    collectionChoice(in: saved)
                    if saved.plan.checklist == nil && saved.plan.goals.allSatisfy(\.completed) {
                        NavigationLink("Match daily tasks") {
                            DailyGuideView(journal: .device, scope: saved.scope, sample: false, sharedOnly: true)
                        }
                    }
                    if let longer = agenda.longerVisit {
                        Button("Try \(longer.minutes) minutes") { visitMinutes = String(longer.minutes) }
                            .accessibilityHint("Replan this visit. Your usual budget stays the same.")
                            .disabled(updating)
                    }
                    if let addition = agenda.addingGoal {
                        Button("Keep all goals · Try \(addition.minutes) minutes") { visitMinutes = String(addition.minutes) }
                            .accessibilityHint("Add \(addition.goal.title) to this visit. Your usual budget stays the same.")
                            .disabled(updating)
                    }
                    if !agenda.otherVisits.isEmpty {
                        DisclosureGroup("Fit another goal") {
                            Text("These totals keep your scheduled goals. Higher-priority goals that fit go first.")
                                .font(.footnote).foregroundStyle(.secondary)
                            ForEach(agenda.otherVisits.indices, id: \.self) { index in
                                let option = agenda.otherVisits[index]
                                Button("\(option.goal.title) · Try \(option.minutes) minutes") {
                                    visitMinutes = String(option.minutes)
                                }
                                .disabled(updating)
                            }
                        }
                    }
                    if lead == nil { priceTargets(saved, at: now, lead: nil) }
                    NavigationLink("Ask about this visit") {
                        PlanetChat(scope: saved.scope, cards: saved.readings, goals: .device,
                                   visit: VisitQuestion(plan: saved.plan, minutes: Int(visitMinutes),
                                                        skipping: skipped, estimates: estimates,
                                                        firstGoalID: firstGoalID, collectionFocus: visitFocus))
                    }
                    .disabled(updating)
                    if saved.scope.role != nil, !saved.plan.cropBag.isEmpty {
                        if shopFailed { Text("Couldn’t open the shop. You can still check what to keep.") }
                        NavigationLink("Compare this visit’s surplus") {
                            BagSaleView(plan: visit, shop: shop, sample: false, availableMinutes: Int(visitMinutes),
                                        skipped: skipped, firstGoalID: firstGoalID)
                        }
                    }
                    ForEach(agenda.skipped) { goal in
                        Button("Bring back · \(goal.title)") { skipped.remove(goal.id) }.disabled(updating)
                    }
                    ForEach(agenda.needsEstimate) { goal in
                        Button("Estimate · \(goal.title)") { editing = goal }.disabled(updating)
                        tryEstimate(goal)
                    }
                    ForEach(agenda.outsideBudget) { goal in
                        Button { editing = saved.plan.goals.first { $0.id == goal.id } } label: {
                            VStack(alignment: .leading) {
                                Text("Edit · \(goal.title)")
                                if let minutes = goal.minutes {
                                    Text("Outside this budget · \(minutes) min").font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                        }.disabled(updating)
                        tryEstimate(goal)
                    }
                } else {
                    Text("Enter a whole number from 1 to 1440 minutes.")
                }
                if let finished, saved.plan.goals.contains(where: { $0.id == finished.goal.id && $0.completed }) {
                    Button("Undo finish · \(finished.goal.title)") {
                        let restored = visitMinutes == finished.after ? finished.before : visitMinutes
                        change(finished.goal, completed: false, minutes: restored)
                    }
                    .accessibilityIdentifier("undo-first-goal")
                    .disabled(updating)
                }
                Button("Add goal") { editing = PlayGoal(title: "") }.disabled(updating)
                NavigationLink("Edit this plan") {
                    PlayPlanView(journal: .device, scope: saved.scope, readings: saved.readings)
                }
                if saved.scope.role != nil, !saved.plan.collectionNotes.isEmpty {
                    NavigationLink("My collection notes") { CollectionNotesView(journal: .device, scope: saved.scope) }
                }
                if let checklist = saved.plan.checklist, !validMinutes(visitMinutes) {
                    NavigationLink("Saved checklist") {
                        SavedChecklistView(journal: .device, scope: saved.scope, checklist: checklist)
                    }
                }
                if saved.scope == .personal, !saved.plan.watches.isEmpty {
                    if shopFailed { Text("Couldn’t open the shop to check price targets.") }
                    NavigationLink("Check price watches") { HomeShopView() }
                }
                if let card = saved.rosterCard {
                    NavigationLink("Resident birthdays") {
                        ResidentBirthdayView(card: card, journal: .device, scope: saved.scope, sample: false) { updated in
                            self.saved?.plan = updated
                        }
                    }
                    NavigationLink("Plan Neighbor visits") {
                        NeighborRoundView(card: card, journal: .device, scope: saved.scope) { updated in
                            self.saved?.plan = updated
                        }
                    }
                }
            } else if failed {
                Text("Couldn’t open this plan.")
                Button("Try again") { attempt += 1 }
            } else {
                ProgressView("Opening plan…")
            }
        }
    }

    var body: some View {
        let minutes = Int(visitMinutes) ?? saved?.plan.minutes
        let visit = saved?.plan.forVisit(estimates: estimates)
        let agenda = validMinutes(visitMinutes)
            ? visit?.agenda(availableMinutes: minutes, skipping: skipped, firstGoalID: firstGoalID) : nil
        let updates = shop?.priceChanges(minutes: minutes, agenda: saved?.scope == .personal ? agenda : nil) ?? []
        let now = Date.now
        TimelineView(.explicit([now] + updates.filter { $0 > now })) { context in
            List {
                controls()
                suggestions(at: context.date, visit: visit, agenda: agenda)
            }
        }
        .sheet(item: $editing) { goal in
            if let saved {
                PlayGoalEditor(goal: goal, existing: saved.plan.goals.contains { $0.id == goal.id },
                               journal: .device, scope: saved.scope, sample: false,
                               save: { edited in
                                   let plan = try await PlayGoalJournal.device.save(edited, in: saved.scope)
                                   estimates[edited.id] = nil
                                   self.saved?.plan = plan
                               }, delete: {
                                   let plan = try await PlayGoalJournal.device.delete(goal.id, in: saved.scope)
                                   estimates[goal.id] = nil
                                   self.saved?.plan = plan
                               })
            }
        }
        .alert("Time for this visit", isPresented: Binding(get: { estimating != nil }, set: {
            if !$0 { estimating = nil }
        }), presenting: estimating) { goal in
            TextField("Minutes for this goal", text: $duration).keyboardType(.numberPad)
            Button("Try estimate") { estimates[goal.id] = Int(duration) }
                .disabled(!(1...1440).contains(Int(duration) ?? 0))
            if estimates[goal.id] != nil {
                Button("Use saved time") { estimates[goal.id] = nil }
            }
            Button("Cancel", role: .cancel) {}
        } message: { goal in
            Text("Enter 1 to 1440 minutes for “\(goal.title)”. Your saved plan stays the same.")
        }
        .alert("Couldn’t update this goal", isPresented: $changeFailed) {
            Button("Reload plan") { attempt += 1 }
        } message: { Text("Your visit time is unchanged. Check the saved plan and try again.") }
        .task(id: attempt) {
            failed = false
            do {
                var scope = PlayGoalScope.personal
                var progress: OmnidexProgress?
                var readings: [PlanetReading] = []
                if let role {
                    scope = PlayGoalScope(journalID: try await journal.journalID(), role: role)
                    readings = try await journal.readings(for: role)
                    progress = OmnidexProgress(for: role, in: readings)
                }
                let plan = try await PlayGoalJournal.device.read(scope)
                let needsShop = scope == .personal ? !plan.watches.isEmpty : !plan.cropBag.isEmpty
                if needsShop {
                    do { shop = try await HomeShopJournal.device.read(); shopFailed = false }
                    catch { shop = nil; shopFailed = true }
                } else {
                    shop = nil
                    shopFailed = false
                }
                try Task.checkCancellation()
                if let previous = saved?.plan {
                    estimates = estimates.filter { id, _ in
                        let current = plan.goals.first { $0.id == id }
                        return current != nil && current?.minutes == previous.goals.first { $0.id == id }?.minutes
                    }
                }
                saved = Visit(scope: scope, readings: readings, progress: progress, plan: plan)
            } catch {
                if !Task.isCancelled { saved = nil; failed = true }
            }
        }
    }

    private func finishLabel(_ remaining: Int?) -> String {
        guard let remaining else { return "Finish this goal" }
        if remaining == 0 { return "Finish this goal and end the visit" }
        return "Finish and plan for \(remaining) min"
    }

    private func change(_ goal: PlayGoal, completed: Bool, minutes: String) {
        guard let saved, !updating else { return }
        let before = visitMinutes
        updating = true
        Task {
            defer { updating = false }
            do {
                let plan = try await PlayGoalJournal.device.setCompleted(completed, id: goal.id, in: saved.scope)
                self.saved?.plan = plan
                finished = completed ? (goal, before, minutes) : nil
                if visitMinutes == before { visitMinutes = minutes }
            } catch { changeFailed = true }
        }
    }
}
