import PlanetCore
import SwiftUI

/// Changing the hour or weather recalculates the route locally against the loaded catalogue.
struct CreatureOutingView: View {
    @Environment(\.gameNames) private var gameNames
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    @State private var guide: CreatureGuide?
    @State private var plan: PlayGoals?
    @State private var lastCatch: CollectionNote?
    @FocusState private var searching: Bool
    @FocusState private var filtering: Bool
    @State private var conditions: CreatureGuide.Conditions
    @State private var query = ""
    @State private var wantedQuery: String
    @State private var vignetteRead: (table: ReferenceTable, at: Date)?
    @State private var vignetteAttempt: Int
    @State private var vignetteReadFailed = false
    @State private var error: String?
    @State private var attempt = 0
    @State private var saving = false

    init(journal: PlayGoalJournal, scope: PlayGoalScope, sample: Bool, clue: String = "",
         conditions: CreatureGuide.Conditions = .init(), includeVignettes: Bool = false) {
        self.journal = journal
        self.scope = scope
        self.sample = sample
        _wantedQuery = State(initialValue: clue)
        _conditions = State(initialValue: conditions)
        _vignetteAttempt = State(initialValue: includeVignettes && !sample ? 1 : 0)
    }

    var body: some View {
        GuidePage(.catching, title: "Creature outing") {
            if let error {
                Section {
                    Text(error)
                    Button("Reload") { attempt += 1 }
                }
            }
            if let guide, let plan {
                let wanted = plan.wantedCreatures(matching: wantedQuery, names: gameNames)
                let outing = guide.outing(for: wanted, conditions: conditions)
                if let notice = guide.directory.notice(copy: .player) { Text(notice).font(.footnote) }
                Section {
                    if !sample { CreatureHomesRow(plan: plan) }
                    NavigationLink("What did I see?") {
                        CreatureSightingView(journal: journal, scope: scope, sample: sample, directory: guide.directory,
                                             initial: .init(habitat: "", conditions: conditions)) { name, report in
                            query = name
                            conditions = report
                        }
                    }
                    TextField("Find a creature by name", text: $query)
                        .focused($searching)
                    if !query.isEmpty {
                        let found = guide.creatures.filter { $0.containsName(query) }
                        if found.isEmpty { Text("No matching names.") }
                        ForEach(found) { creature in
                            VStack(alignment: .leading) {
                                Text(creature.title).font(.headline)
                                Text(creature.clues(copy: .player)).font(.subheadline)
                                if !sample { CreatureHomesRow(creature: creature.id, plan: plan) }
                                if let note = guide.entry(for: creature, in: plan) {
                                    Text(note.state.displayTitle).foregroundStyle(.secondary)
                                } else {
                                    Button("Look for \(creature.title)") {
                                        record(creature.title, as: .wanted, replacing: nil, catalogueID: creature.id)
                                    }.disabled(saving)
                                }
                            }
                        }
                    }
                } header: {
                    GuideHeading(sample ? String(localized: "Sample creatures") : String(localized: "Find a target"))
                } footer: {
                    Text("Add a creature to this planet’s wanted list. Search and matching happen on this device.")
                }
                if !wanted.isEmpty || !wantedQuery.isEmpty {
                    GuideSection("On your wanted list") {
                        TextField("Wanted creature or clue", text: $wantedQuery)
                            .focused($filtering)
                        if !wantedQuery.isEmpty {
                            if wanted.isEmpty { Text("No wanted creatures match this search.") }
                            Button("Show all wanted creatures") {
                                filtering = false
                                wantedQuery = ""
                            }
                        }
                    }
                }
                if !outing.targets.isEmpty {
                    CreatureConditionsView(conditions: $conditions)
                    Section {
                        if conditions.includesIslets, let notice = guide.isletNotice {
                            Text(notice).font(.footnote)
                            if guide.missingIslets { Button("Retry islet routes") { attempt += 1 } }
                        }
                        if outing.stops.isEmpty && !(conditions.includesIslets && guide.missingIslets) {
                            Text("No matching stops listed. Check the habitats below.")
                        }
                        ForEach(outing.stops) { stop in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(stop.title(copy: .player)).font(.headline)
                                Text(stop.summary(for: conditions, copy: .player))
                                if let unlock = stop.unlock { Text(unlock).font(.footnote).foregroundStyle(.secondary) }
                            }
                        }
                    } header: { GuideHeading(conditions.includesIslets ? String(localized: "Possible islet stops") : String(localized: "Possible catches here")) } footer: {
                        if conditions.includesIslets {
                            Text("Stops with more matches come first. Other possible catches break ties. Check access in game.")
                        }
                        Text("Check conditions in game. Missing rules and exact changeover hours stay on the list.")
                    }
                    if let later = outing.later {
                        Section {
                            Text(later.suggestion(copy: .player))
                            if let unlock = later.stop.unlock {
                                Text(unlock).font(.footnote).foregroundStyle(.secondary)
                            }
                        } header: {
                            GuideHeading(conditions.includesIslets ? String(localized: "Later on the islets") : String(localized: "Later here"))
                        } footer: {
                            Text("This hour is inside a listed window. Check the weather and season again before you go.")
                        }
                    }
                    if !sample { vignetteStops(for: outing.targets) }
                    GuideSection("Your targets") {
                        ForEach(outing.targets) { creature in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(creature.title).font(.headline)
                                Text(creature.fit(conditions).displayTitle)
                                Text(creature.clues(copy: .player)).font(.subheadline).foregroundStyle(.secondary)
                                if !sample { CreatureHomesRow(creature: creature.id, plan: plan) }
                                if let entry = guide.entry(for: creature, in: plan) {
                                    if !entry.note.isEmpty { Text("Your note: \(entry.note)") }
                                    Button("Caught \(gameNames.note(entry))") {
                                        record(entry.name, as: .discovered, replacing: entry, catalogueID: creature.id)
                                    }.buttonStyle(.bordered).disabled(saving)
                                }
                            }
                        }
                    }
                }
                if !outing.unmatched.isEmpty {
                    GuideSection("No unique match") { Text(outing.unmatched.joined(separator: ", ")) }
                }
                if !sample {
                    Link("Community data from Miracle Parade", destination: URL(string: "https://miracleparade.com")!)
                }
            } else if error == nil {
                ProgressView("Checking creatures and islets…")
            } else if !sample && plan != nil {
                NavigationLink("What did I see?") {
                    CreatureSightingView(journal: journal, scope: scope,
                                         initial: .init(habitat: "", conditions: conditions))
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) {
            if let lastCatch {
                VStack(spacing: 6) {
                    Text("Recorded \(gameNames.note(lastCatch)) as discovered in your notes.").font(.subheadline)
                    Button("Undo catch") { record(lastCatch.name, as: .wanted, replacing: lastCatch) }
                        .disabled(saving)
                }
                .frame(maxWidth: .infinity).padding().background(.bar)
            }
        }
        .task(id: [String(attempt), gameNames.code]) {
            error = nil
            do {
                plan = try await journal.read(scope)
                if sample { guide = try CreatureGuide.sample() }
                else {
                    let result = try await CreatureGuide.load(language: gameNames.code, copy: .player)
                    try Task.checkCancellation()
                    guide = result
                }
            } catch {
                if !Task.isCancelled { self.error = PlayerError.message(error, fallback: "Couldn’t complete this check. Try again.") }
            }
        }
        .task(id: [String(vignetteAttempt), gameNames.code]) {
            guard vignetteAttempt > 0 else { return }
            vignetteReadFailed = false
            do {
                let table = try await CatalogueReader.shared.referenceTable("vignettes", language: gameNames.code)
                try Task.checkCancellation()
                vignetteRead = (table, .now)
            } catch {
                if !Task.isCancelled { vignetteReadFailed = true }
            }
        }
    }

    private func vignetteStops(for targets: [CreatureGuide.Creature]) -> some View {
        Section {
            if let reading = vignetteRead {
                let leads = reading.table.vignetteLeads(for: targets)
                if leads.isEmpty { Text("No published Vignettes list these targets.") }
                ForEach(leads) { lead in
                    NavigationLink {
                        OutingVignetteView(lead: lead, readAt: reading.at, journal: journal, scope: scope)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(lead.match.displayName ?? lead.name).font(.headline)
                            Text(lead.creatures.map(\.title).joined(separator: ", ")).font(.subheadline)
                        }
                    }
                }
            } else if vignetteAttempt == 0 || vignetteReadFailed {
                if vignetteReadFailed { Text("Couldn’t open the Vignette guide.") }
                Button("Check Vignettes for these creatures") { vignetteAttempt += 1 }
            } else { ProgressView("Checking Vignettes…") }
        } header: {
            GuideHeading("Vignettes on your planet")
        } footer: {
            Text("A listed setup may attract these creatures. Check its placement and catch conditions in game.")
        }
    }

    private func record(_ name: String, as state: CollectionNote.State, replacing previous: CollectionNote?, catalogueID: String? = nil) {
        saving = true
        searching = false
        Task { @MainActor in
            defer { saving = false }
            do {
                let saved = try await journal.recordCollection(name, category: .creatures, state: state,
                                                                replacing: previous, in: scope, catalogueID: catalogueID)
                plan = try await journal.read(scope)
                lastCatch = state == .discovered ? saved : nil
                query = ""
                error = nil
            } catch { self.error = String(localized: "Couldn’t confirm the change. Reload your notes to check \(name).", locale: PlayerLanguage.locale) }
        }
    }
}

private struct OutingVignetteView: View {
    @Environment(\.gameNames) private var gameNames
    let lead: ReferenceTable.VignetteLead
    let readAt: Date
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    @State private var draft: PlayGoal?
    @State private var goalMoment: GoalMoment?
    @State private var saved = false

    var body: some View {
        GuidePage(.catching, title: lead.match.displayName ?? lead.name) {
            GuideSection("May attract") { Text(lead.creatures.map(\.title).joined(separator: ", ")) }
            GuideSection("Published setup") {
                ForEach(lead.match.displayFields.filter { $0.id != "name" && $0.id != "attracts" }) { field in
                    LabeledContent(field.displayLabel, value: field.displayValue(copy: .player))
                }
                if saved { Text("Added to your play plan").foregroundStyle(.secondary) }
                else if let goal = lead.match.vignetteGoal(readAt: readAt, language: gameNames.code, copy: .player) {
                    Button("Plan this setup") { draft = goal }
                }
            }
            Link("Vignette catalogue on Miracle Parade", destination: ReferenceTable.source("vignettes"))
        }
        .goalMomentOffer($goalMoment, in: scope)
        .sheet(item: $draft) { goal in
            PlayGoalEditor(goal: goal, existing: false, journal: journal, scope: scope, sample: false,
                           onFinish: { goalMoment = $0 },
                           save: { edited in
                               _ = try await journal.save(edited, in: scope)
                               saved = true
                           }, delete: {})
        }
    }
}

/// Opens the public guide in place on the existing catching screen.
private struct CreatureHomesRow: View {
    @Environment(\.gameNames) private var gameNames
    var creature: String? = nil
    let plan: PlayGoals
    @State private var expanded = false
    @State private var report: CreatureHomes.Report?
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            if expanded {
                details
                    .task(id: [gameNames.code, String(attempt), creature ?? ""]) {
                        failed = false
                        report = nil
                        do {
                            let answer = try await CreatureHomes.load(creature: creature, language: gameNames.code, plan: plan, copy: .player)
                            try Task.checkCancellation()
                            report = answer
                        } catch {
                            if !Task.isCancelled { failed = true }
                        }
                    }
            }
        } label: {
            if creature == nil { Text("Homes for creatures") }
            else { Text("Where could it live?") }
        }
    }

    @ViewBuilder private var details: some View {
        if let report {
            ForEach(report.notes, id: \.self) { Text($0).font(.footnote) }
            ForEach(report.homes) { home in
                VStack(alignment: .leading, spacing: 4) {
                    Text(home.name).font(.headline)
                    Text(home.lines.joined(separator: "\n")).font(.subheadline)
                }
            }
            if !report.catchClues.isEmpty {
                Text(report.catchClues.joined(separator: "\n")).font(.subheadline)
            }
            if let crafting = report.crafting {
                DisclosureGroup("Crafting and my bag") {
                    Text(crafting).font(.subheadline)
                }
            }
            if !report.attractions.isEmpty {
                Text("Vignettes that attract creatures").font(.headline)
                ForEach(report.attractions) { Text($0.line) }
                Link("How to build a Vignette", destination: URL(string: "https://miracleparade.com/guides/vignettes")!)
            }
            Link("Furniture guide from Miracle Parade", destination: URL(string: "https://miracleparade.com/furniture")!)
        } else if failed {
            Text("Couldn’t open the creature homes guide.")
            Button("Try again") { attempt += 1 }
        } else {
            ProgressView("Opening creature homes…")
        }
    }
}

private struct CreatureConditionsView: View {
    @Binding var conditions: CreatureGuide.Conditions

    var body: some View {
        GuideSection("On your planet") {
            Picker("Location", selection: $conditions.biome) {
                Text("Any").tag(CreatureGuide.Biome?.none)
                ForEach(CreatureGuide.Biome.allCases, id: \.self) { Text($0.title(copy: .player)).tag(Optional($0)) }
            }
            .accessibilityIdentifier("outing-location")
            Picker("Season", selection: $conditions.season) {
                Text("Any").tag(CreatureGuide.Season?.none)
                ForEach(CreatureGuide.Season.allCases, id: \.self) { Text($0.displayTitle).tag(Optional($0)) }
            }
            Picker("Weather", selection: $conditions.weather) {
                Text("Any").tag(CreatureGuide.Weather?.none)
                ForEach(CreatureGuide.Weather.allCases, id: \.self) { Text($0.displayTitle).tag(Optional($0)) }
            }
            Picker("In-game hour", selection: $conditions.hour) {
                Text("Any").tag(Int?.none)
                ForEach(0..<24, id: \.self) { hour in Text("\(hour):00").tag(Optional(hour)) }
            }
        }
    }
}

/// A fresh check starts with the original clues. Exploring another hour leaves the saved goal intact.
struct SavedSightingLink: View {
    let sighting: CreatureGuide.Sighting
    let scope: PlayGoalScope
    let sample: Bool

    var body: some View {
        NavigationLink("Check saved clues") {
            CreatureSightingView(journal: nil, scope: scope, sample: sample, initial: sighting)
        }
    }
}

/// A clue can become a play-plan draft without claiming that the player identified a creature.
struct CreatureSightingView: View {
    let journal: PlayGoalJournal?
    let scope: PlayGoalScope
    let sample: Bool
    let choose: ((String, CreatureGuide.Conditions) -> Void)?
    let addToGoal: ((CreatureGuide.Sighting) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.gameNames) private var gameNames
    @State private var directory: CreatureGuide.Directory?
    @State private var renaming = false
    @State private var sighting: CreatureGuide.Sighting
    @State private var revealed: CreatureGuide.Sighting?
    @State private var draft: PlayGoal?
    @State private var goalMoment: GoalMoment?
    @State private var saved: String?
    @State private var failure: String?
    @State private var attempt = 0

    init(journal: PlayGoalJournal?, scope: PlayGoalScope, sample: Bool = false, directory: CreatureGuide.Directory? = nil,
         initial: CreatureGuide.Sighting = .init(habitat: ""),
         addToGoal: ((CreatureGuide.Sighting) -> Void)? = nil,
         choose: ((String, CreatureGuide.Conditions) -> Void)? = nil) {
        self.journal = journal
        self.scope = scope
        self.sample = sample
        self.choose = choose
        self.addToGoal = addToGoal
        _directory = State(initialValue: directory)
        _sighting = State(initialValue: initial)
    }

    var body: some View {
        GuidePage(.catching, title: "What did I see?") {
            if directory == nil {
                if let failure {
                    Text(failure)
                    Button("Reload") { attempt += 1 }
                } else {
                    ProgressView("Opening the creature directory…")
                }
            }
            if directory != nil || !sample {
                let habitats = Set(directory?.creatures.compactMap(\.habitat) ?? CreatureGuide.knownHabitats)
                if let notice = directory?.notice(copy: .player) { Text(notice).font(.footnote) }
                Section {
                    Picker("Habitat", selection: $sighting.habitat) {
                        Text("Choose a place").tag("")
                        if !sighting.habitat.isEmpty && !habitats.contains(sighting.habitat) {
                            Text("\(CreatureGuide.habitatTitle(sighting.habitat, copy: .player)) · Not in this list").tag(sighting.habitat)
                        }
                        ForEach(habitats.sorted(), id: \.self) { Text(CreatureGuide.habitatTitle($0, copy: .player)).tag($0) }
                    }
                    .accessibilityIdentifier("sighting-habitat")
                    if !sighting.habitat.isEmpty {
                        Picker("Shadow size", selection: $sighting.shadow) {
                            Text("Not sure").tag(CreatureGuide.Shadow?.none)
                            ForEach(CreatureGuide.Shadow.allCases, id: \.self) { Text($0.title(copy: .player)).tag(Optional($0)) }
                        }
                    }
                } header: {
                    GuideHeading(sample ? String(localized: "Sample sighting") : String(localized: "Where did you see it?"))
                } footer: {
                    Text("Use only what you noticed in the game. Names stay hidden until you ask.")
                }
                if !sighting.habitat.isEmpty {
                    let leads = directory.map { sighting.candidates(in: $0.creatures) } ?? []
                    let showingNames = revealed == sighting
                    Section {
                        if directory != nil {
                            Text(sighting.hint(for: leads, copy: .player))
                        } else {
                            Text(sighting.clues(copy: .player))
                        }
                        if !leads.isEmpty {
                            Button(showingNames ? String(localized: "Hide names") : String(localized: "Show possible names")) {
                                revealed = showingNames ? nil : sighting
                            }
                        }
                        if let addToGoal {
                            Button("Add this sighting") {
                                addToGoal(sighting)
                                dismiss()
                            }
                        } else if journal != nil {
                            if let saved {
                                Text("In your plan · \(saved)").foregroundStyle(.secondary)
                            } else {
                                Button(scope.role == nil ? String(localized: "Keep clue in personal plan") : String(localized: "Keep clue in planet plan")) {
                                    draft = sighting.goal()
                                }
                            }
                        }
                    } header: {
                        GuideHeading("Field clues")
                    } footer: {
                        if directory != nil {
                            Text("Counts include uncertain entries and omit missing traits. Locations can overlap.")
                        } else {
                            Text("Matches need the creature directory. Your observations are still available here.")
                        }
                    }
                    if showingNames {
                        ForEach(leads) { lead in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(lead.creature.title).font(.headline)
                                Text(lead.confidence(copy: .player))
                                Text(lead.creature.clues(copy: .player)).font(.subheadline).foregroundStyle(.secondary)
                                if let choose {
                                    Button("Use \(lead.creature.title) in outing") {
                                        choose(lead.creature.title, sighting.conditions)
                                        dismiss()
                                    }
                                }
                            }
                        }
                    }
                    CreatureConditionsView(conditions: $sighting.conditions)
                }
                if directory != nil && !sample {
                    Text("Miracle Parade · Creature directory").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .goalMomentOffer($goalMoment, in: scope)
        .sheet(item: $draft) { item in
            if let journal {
                PlayGoalEditor(goal: item, existing: false, journal: journal, scope: scope, sample: sample,
                               onFinish: { goalMoment = $0 },
                               save: { edited in
                                   _ = try await journal.save(edited, in: scope)
                                   saved = edited.title
                               }, delete: {})
            }
        }
        .onChange(of: sighting) { _ in
            revealed = nil
            saved = nil
        }
        .onChange(of: sighting.habitat) { _ in sighting.shadow = nil }
        // Keep the names on screen until the other language has loaded.
        .onChange(of: gameNames.code) { _ in
            guard !sample else { return }
            renaming = true
            attempt += 1
        }
        .task(id: attempt) {
            guard directory == nil || renaming else { return }
            failure = nil
            do {
                #if targetEnvironment(simulator)
                if ProcessInfo.processInfo.environment["JOURNAL_TEST_OFFLINE_SIGHTING"] == "1" {
                    throw URLError(.notConnectedToInternet)
                }
                #endif
                if sample { directory = try CreatureGuide.sample().directory }
                else {
                    let language = AdviceLanguage.player.usesLocalizedProse ? gameNames.code : "eng"
                    let result = try await CreatureGuide.loadDirectory(language: language, copy: .player)
                    try Task.checkCancellation()
                    directory = result
                    renaming = false
                }
            } catch {
                if !Task.isCancelled { failure = PlayerError.message(error, fallback: "Couldn’t complete this check. Try again.") }
            }
        }
    }
}

extension CreatureGuide.Fit {
    var displayTitle: String {
        switch self {
        case .possible: String(localized: "Check here")
        case .unknown: String(localized: "Check conditions")
        case .outside: String(localized: "Outside your conditions")
        }
    }
}
