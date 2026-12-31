import PlanetCore
import PlanetTools
import SwiftUI

struct DailyTaskScreenshot {
    let lines: [String]
    let capturedAt: Date?

    var observation: DailyGuide.Checklist.Observation { .screenshot(capturedAt: capturedAt) }

    func shows(_ entry: DailyGuide.Entry) -> Bool {
        lines.contains { line in
            line.localizedCaseInsensitiveCompare(entry.title) == .orderedSame ||
                line.localizedCaseInsensitiveCompare(entry.action) == .orderedSame
        }
    }
}

struct DailyTaskReviewButton: View {
    let scope: PlayGoalScope
    let page: MemoryPage
    var recognizedLines: [String]? = nil
    @State private var reviewing = false
    @State private var screenshot: DailyTaskScreenshot?
    @State private var failed = false

    var body: some View {
        if page.allowsRecall, page.title == ScreenshotText.Subject.taskBoard.journalTitle,
           page.pictures.count == 1, let key = page.pictures.first {
            Button("Review open tasks") {
                screenshot = nil
                failed = false
                reviewing = true
            }
            .sheet(isPresented: $reviewing) {
                NavigationStack {
                    Group {
                        if let screenshot {
                            DailyGuideView(journal: .device, scope: scope, sample: false, screenshot: screenshot)
                        } else if failed {
                            Text("Couldn’t open this screenshot. Check that the page still has its original and allows recall.")
                                .padding()
                        } else {
                            ProgressView("Reading the saved screenshot…")
                        }
                    }
                    .navigationTitle("Review open tasks")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Done") { reviewing = false } }
                    }
                }
                .task {
                    do {
                        let original = try await MemoryBook.device.picture(key, on: page, in: scope, forAssistant: true)
                        let lines: [String]
                        if let recognizedLines { lines = recognizedLines }
                        else { lines = (try? await ScreenshotText.read(original))?.snippets ?? [] }
                        try Task.checkCancellation()
                        screenshot = DailyTaskScreenshot(lines: lines, capturedAt: page.happenedAt)
                    } catch is CancellationError {
                        return
                    } catch {
                        failed = true
                    }
                }
            }
        }
    }
}

struct DailyGuideView: View {
    @Environment(\.gameNames) private var gameNames
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    var screenshot: DailyTaskScreenshot? = nil
    @State var sharedOnly = false
    @State private var showAllTasks = false
    @State private var guide: DailyGuide?
    @State private var query = ""
    @State private var board: DailyGuide.Board?
    @State private var openIDs: [Int] = []
    @State private var completed = ""
    @State private var draft: DailyGuide.Activity?
    @State private var goalMoment: GoalMoment?
    @State private var saved = Set<String>()
    @State private var attempt = 0
    @State private var failure: String?
    @State private var checklist: DailyGuide.Checklist?
    @State private var replacing = false
    @State private var addedSummary: String?
    @State private var saveError: String?
    @State private var saving = false
    @State private var adding = false

    var body: some View {
        ScrollViewReader { proxy in
            boards.toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    if !openIDs.isEmpty {
                        Button("Selected (\(openIDs.count))") {
                            proxy.scrollTo("selection", anchor: .top)
                        }
                    }
                    // The list below stays usable before a public guide has ever loaded.
                    Button("Add by name") { adding = true }
                        .disabled(saving)
                }
            }
            // The page reads the plan again once the form is gone. A change handed over while the form
            // was closing reached the plan, but not always the page.
            .sheet(isPresented: $adding, onDismiss: { Task { await readChecklist() } }) {
                TaskByNameForm(journal: journal, scope: scope, checklist: checklist, observation: screenshot?.observation)
            }
        }
    }

    /// A screenshot review comes up as a sheet, which stays a plain list. From the Almanac this is a guide page.
    @ViewBuilder private func page<Rows: View>(@ViewBuilder rows: () -> Rows) -> some View {
        if screenshot == nil {
            GuidePage(.daily, title: "Daily tasks", content: rows)
        } else {
            List(content: rows)
                .tabletReadingWidth()
                .navigationTitle("Review open tasks")
        }
    }

    private var boards: some View {
        page {
            if let screenshot {
                Section {
                    if let evidence = screenshot.observation.note(copy: .player) { Text(evidence).font(.footnote).foregroundStyle(.secondary) }
                    Toggle("Show all guide tasks", isOn: $showAllTasks)
                } footer: {
                    Text("Select only tasks you can confirm are still open. Matching text can appear on several boards or sets.")
                }
            }
            if openIDs.isEmpty {
                NavigationLink("In-game launch rewards") { LaunchRewardsView() }
                if scope.role != nil {
                    NavigationLink("Plan before reset") { BeforeResetView(journal: journal, scope: scope, sample: sample) }
                }
            }
            if openIDs.isEmpty, let checklist {
                NavigationLink("Saved checklist") {
                    SavedChecklistView(journal: journal, scope: scope, checklist: checklist, sample: sample) {
                        self.checklist = $0.checklist
                    }
                }
            }
            if let addedSummary { Text(addedSummary).font(.footnote) }
            if let guide {
                if let notice = guide.offlineNotice(copy: .player) { Text(notice).font(.footnote) }
                if !openIDs.isEmpty { activities(guide).id("selection") }
                Section {
                    Picker("Board", selection: $board) {
                        Text("All boards").tag(DailyGuide.Board?.none)
                        ForEach(DailyGuide.Board.allCases, id: \.self) { item in
                            Text(item.label(copy: .player)).tag(Optional(item))
                        }
                    }
                    Toggle("Shared objectives only", isOn: $sharedOnly)
                    if sharedOnly {
                        Text("A match includes the other boards with the same objective. Select only tasks open in your game.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if board == .bazaar {
                        TextField("First tasks completed", text: $completed).keyboardType(.numberPad)
                        if let count = Int(completed), count >= 0 {
                            Text(guide.bazaarProgress(completed: count, copy: .player))
                        } else if !completed.isEmpty {
                            Text("Enter a whole number, starting at zero.")
                        }
                    }
                } footer: {
                    Text("Pick open tasks. Save the checklist to keep it in your plan after leaving this screen. Goals are saved separately.")
                }
                let found = guide.search(query, on: board, sharedOnly: sharedOnly)
                let matches = if let screenshot, !showAllTasks { found.filter(screenshot.shows) } else { found }
                Section {
                    if matches.isEmpty {
                        if screenshot != nil && !showAllTasks {
                            Text("No matching screenshot text. Browse all tasks or add one by name.")
                        } else {
                            Text(sharedOnly ? String(localized: "No shared objectives found. Try another word or turn off the filter.")
                                 : String(localized: "No matching tasks. Try a shorter title or choose All boards."))
                        }
                    }
                    ForEach(matches) { item in
                        let selected = openIDs.contains(item.id)
                        VStack(alignment: .leading, spacing: 5) {
                            let localizes = AdviceLanguage.player.usesLocalizedProse
                            Text(localizes ? guide.playerAction(item, gameLanguage: gameNames.language) : item.action)
                                .font(.headline)
                            let title = localizes ? guide.playerTitle(item, gameLanguage: gameNames.language) : item.title
                            let label = item.label(copy: .player, title: title)
                            Text(([label, localizes ? guide.playerNote(item) : item.note, item.prizes].filter { !$0.isEmpty }).joined(separator: "\n"))
                                .foregroundStyle(.secondary)
                            Button(selected ? String(localized: "Remove from this visit") : String(localized: "Add to this visit")) {
                                addedSummary = nil
                                if selected { openIDs.removeAll { $0 == item.id } }
                                else { openIDs.append(item.id) }
                            }
                            .buttonStyle(.borderless)
                            .disabled(saving)
                            .accessibilityLabel(selected
                                ? String(localized: "Remove \(label)")
                                : String(localized: "Add \(label)"))
                        }
                    }
                } header: {
                    GuideHeading(sample ? String(localized: "Sample tasks") : String(localized: "Miracle Parade · Tasks"))
                } footer: {
                    Text("Check the active season and rewards in game. First Bazaar milestones are one-time rewards.")
                }
                if !sample { Link("Miracle Parade · Tasks", destination: DailyGuide.source) }
            } else if let failure {
                Text(failure)
                Text("Use Add by name to keep a checklist without the guide.").font(.footnote)
                Button("Try again") { attempt += 1 }
            } else { ProgressView("Opening task boards…") }
        }
        .scrollDismissesKeyboard(.immediately)
        .searchable(text: $query, prompt: Text("Task, objective or set"))
        .task(id: [String(attempt), gameNames.code]) {
            await readChecklist()
            // Task IDs come from the English board, including when names and rewards change language.
            failure = nil
            do {
                let result = try await DailyGuide.load(using: sample ? .examples() : .shared, language: gameNames.code)
                try Task.checkCancellation()
                guide = result
            } catch {
                if !Task.isCancelled { failure = PlayerError.message(error, fallback: "Couldn’t complete this check. Try again.") }
            }
        }
        .alert("Checklist", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
            Button("OK") { saveError = nil }
        } message: { Text(saveError ?? "") }
        .goalMomentOffer($goalMoment, in: scope)
        .sheet(item: $draft) { item in
            PlayGoalEditor(goal: item.goal(sample: sample, guide: guide, gameLanguage: gameNames.language),
                           existing: false, journal: journal, scope: scope, sample: sample,
                           onFinish: { goalMoment = $0 },
                           save: { edited in
                               _ = try await journal.save(edited, in: scope)
                               saved.insert(item.id)
                           }, delete: {})
        }
    }

    private func activities(_ guide: DailyGuide) -> some View {
        let activities = guide.activities(openIDs: openIDs)
        return Section {
            ForEach(activities) { activity in
                VStack(alignment: .leading, spacing: 5) {
                    Text(activity.tasks.first.map { guide.playerAction($0, gameLanguage: gameNames.language) } ?? activity.action).font(.headline)
                    ForEach(activity.tasks) { item in
                        let title = AdviceLanguage.player.usesLocalizedProse
                            ? guide.playerTitle(item, gameLanguage: gameNames.language) : item.title
                        Text(item.label(copy: .player, title: title))
                            .font(.subheadline)
                    }
                    if saved.contains(activity.id) {
                        Text("Added to your play plan").foregroundStyle(.secondary)
                    } else {
                        Button("Plan “\(activity.tasks.first.map { guide.playerAction($0, gameLanguage: gameNames.language) } ?? activity.action)”") { draft = activity }
                            .buttonStyle(.borderless)
                    }
                }
            }
            if let footprints = Snowfall.Footprints(activities) {
                NavigationLink("Compare Snowfall Keepsakes") {
                    SnowfallView(journal: journal, scope: scope, sample: sample, footprints: footprints)
                }
            }
            let selection = DailyGuide.Checklist(guide: guide, openIDs: openIDs, observation: screenshot?.observation)
            if selection.entries != checklist?.entries || checklist.map({ !Calendar.current.isDateInToday($0.savedAt) }) == true {
                if let checklist {
                    Button(screenshot == nil ? String(localized: "Add to saved checklist") : String(localized: "Save confirmed tasks")) {
                        let now = Date.now
                        let next = checklist.addingMissing(from: guide, openIDs: openIDs, observation: screenshot?.observation,
                                                           confirmingOlderMatches: screenshot != nil, at: now)
                        if next == checklist {
                            openIDs.removeAll()
                            addedSummary = String(localized: "No changes. Use Saved checklist to check a matching counter directly.")
                            return
                        }
                        let added = next.entries.count - checklist.entries.count
                        let rechecked = zip(checklist.entries, next.entries).filter { $0.0 != $0.1 }.count
                        var messages: [String] = []
                        if added > 0 { messages.append(String(localized: "Added \(added) new tasks.", locale: PlayerLanguage.locale)) }
                        if rechecked > 0 { messages.append("Confirmed open: \(rechecked).") }
                        if rechecked == 0 { messages.append(String(localized: "Earlier checkmarks kept.")) }
                        let summary = messages.joined(separator: " ")
                        save(next, summary: summary)
                    }
                    .disabled(saving)
                    Text(screenshot == nil
                         ? String(localized: "Keeps earlier tasks and checkmarks from \(checklist.savedAt.formatted()). Matching counters stay as saved.", locale: PlayerLanguage.locale)
                         : String(localized: "Adds new tasks. A newer dated screenshot can confirm a matching earlier counter."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if checklist == nil || screenshot == nil {
                    Button(checklist == nil ? String(localized: "Save checklist") : String(localized: "Replace saved checklist")) {
                        if checklist != nil { replacing = true }
                        else { save(selection) }
                    }
                    .disabled(saving)
                    .confirmationDialog("Replace your saved tasks and checkmarks?", isPresented: $replacing, titleVisibility: .visible) {
                        Button("Replace checklist", role: .destructive) { save(selection) }
                    }
                }
            }
            if let checklist {
                NavigationLink("Saved checklist") {
                    SavedChecklistView(journal: journal, scope: scope, checklist: checklist, sample: sample) {
                        self.checklist = $0.checklist
                    }
                }
            }
        } header: {
            GuideHeading("This visit · \(openIDs.count) selected", figures: true)
        } footer: {
            Text("Shared objectives come first. Check each counter after you play.")
        }
    }

    private func readChecklist() async {
        do { checklist = try await journal.read(scope).checklist }
        catch { saveError = String(localized: "Couldn’t open the saved checklist.") }
    }

    private func save(_ selection: DailyGuide.Checklist, summary: String? = nil) {
        let previous = checklist
        saving = true
        Task {
            defer { saving = false }
            do {
                try await journal.saveChecklist(selection, replacing: previous, in: scope)
                checklist = selection
                if let summary {
                    openIDs.removeAll()
                    addedSummary = summary
                } else { addedSummary = nil }
            } catch {
                saveError = String(localized: "Couldn’t save this checklist. Reopen Daily tasks to check the current plan.")
            }
        }
    }
}

struct LaunchRewardsView: View {
    var focusedReminder: ReminderOccasion?
    @State private var guide: LaunchRewardGuide?
    @State private var failure = false

    var body: some View {
        GuidePage(.daily, title: "In-game launch rewards") {
            if let focusedReminder { SavedOccasionSummary(occasion: focusedReminder) }
            if let guide {
                Text("Complete \(guide.unlockMemo) to unlock the Event Center.")
                ForEach(guide.events) { event in
                    GuideSection(event.title) {
                        Text(event.nextStep(at: .now, copy: .player)).font(.headline)
                        Text(event.description(copy: .player))
                        if let end = event.endsExclusive {
                            Text("Event Center deadline · \(end.formatted())").font(.footnote)
                            if let occasion = event.reminder, end > .now, occasion.key != focusedReminder?.key {
                                CalendarReminderButton(occasion: occasion)
                            }
                        }
                        Link("Official notice", destination: event.source)
                    }
                }
                Text(LaunchRewardGuide.coverage(copy: .player)).font(.footnote)
            } else if failure {
                Text("Couldn’t open the launch reward guide.")
            } else {
                ProgressView()
            }
        }
        .task {
            do { guide = try LaunchRewardGuide.load() }
            catch { failure = true }
        }
    }
}

private struct TaskByNameForm: View {
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let checklist: DailyGuide.Checklist?
    let observation: DailyGuide.Checklist.Observation?
    @Environment(\.dismiss) private var dismiss
    @State private var board = DailyGuide.Board.footprints
    @State private var title = ""
    @State private var number = ""
    @State private var failure: String?
    @State private var saving = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Board", selection: $board) {
                        ForEach(DailyGuide.Board.allCases, id: \.self) { Text($0.label(copy: .player)).tag($0) }
                    }
                    TextField("Task title in game", text: $title).autocorrectionDisabled()
                    TextField("Set number (optional)", text: $number).keyboardType(.numberPad)
                } footer: {
                    Text("This adds an open task to your saved checklist. Check objectives and rewards in game.")
                }
                if let checklist, !Calendar.current.isDateInToday(checklist.savedAt) {
                    Text("Your checklist started \(checklist.savedAt.formatted()). Check which tasks are still open.")
                }
                if let failure { Text(failure).foregroundStyle(.red) }
            }
            .navigationTitle("Add a task")
            .navigationBarTitleDisplayMode(.inline)
            .barStays()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add task") { save() }
                        .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .disabled(saving)
            .interactiveDismissDisabled(saving)
        }
    }

    private func save() {
        saving = true
        Task { @MainActor in
            defer { saving = false }
            do {
                let setNumber = Int(number)
                if !number.isEmpty && setNumber == nil { throw DailyGuide.Checklist.ReportError.invalid }
                let next = try DailyGuide.Checklist(adding: title, on: board, setNumber: setNumber, to: checklist,
                                                    observation: observation)
                _ = try await journal.saveChecklist(next, replacing: checklist, in: scope)
                dismiss()
            } catch let error as DailyGuide.Checklist.ReportError {
                failure = PlayerError.message(error, fallback: "Couldn’t complete this check. Try again.")
            } catch {
                failure = String(localized: "Couldn’t add this task. Reopen the checklist to see your latest changes.")
            }
        }
    }
}

/// One shared activity can count on several boards. The player confirms each counter separately.
struct ChecklistMove: View {
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let checklist: DailyGuide.Checklist
    let sample: Bool
    let updated: (PlayGoals) -> Void
    @State private var lastChecked: DailyGuide.Entry?
    @State private var catalogue: DailyGuide?
    private var gameLanguage: GameLanguage { .selected }

    private func title(_ entry: DailyGuide.Entry) -> String {
        catalogue?.playerTitle(entry, gameLanguage: gameLanguage)
            ?? DailyGuide.unconfirmedTaskLabel(entry.title, gameLanguage: gameLanguage)
    }

    private func action(_ entry: DailyGuide.Entry) -> String {
        catalogue?.playerAction(entry, gameLanguage: gameLanguage)
            ?? DailyGuide.unconfirmedTaskLabel(entry.action, gameLanguage: gameLanguage)
    }

    @State private var saving = false
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let activity = checklist.currentOpen().first {
                Text(activity.tasks.first.map(action) ?? activity.action).font(.headline)
                Text("Check each counter in game. Your time budget stays the same.").font(.footnote)
                ForEach(activity.tasks) { entry in
                    Button("Mark done · \(entry.label(copy: .player, title: title(entry)))") { change(entry, done: true) }
                }
            } else {
                Text(checklist.advice(language: .player, catalogue: catalogue, gameLanguage: gameLanguage)
                     ?? String(localized: "All selected tasks are checked off."))
            }
            if let entry = lastChecked, checklist.completed.contains(entry.id), checklist.entries.contains(entry) {
                Button("Undo · \(entry.label(copy: .player, title: title(entry)))") { change(entry, done: false) }
            }
        }
        .task(id: gameLanguage) {
            catalogue = try? await DailyGuide.displayCatalogue(gameLanguage: gameLanguage)
        }
        .buttonStyle(.borderless)
        .disabled(saving)
        .alert("Couldn’t update this checklist", isPresented: $failed) {
            Button("Reload plan") { reload() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Check the latest saved selection and try again.") }
        NavigationLink("Saved checklist") {
            SavedChecklistView(journal: journal, scope: scope, checklist: checklist, sample: sample, updated: updated)
        }
        .disabled(saving)
    }

    private func change(_ entry: DailyGuide.Entry, done: Bool) {
        guard !saving else { return }
        guard !done || !checklist.needsRecheck(entry) else { failed = true; return }
        saving = true
        Task {
            defer { saving = false }
            do {
                let next = checklist.changing(entry.id, done: done)
                updated(try await journal.saveChecklist(next, replacing: checklist, in: scope))
                lastChecked = done ? next.entries.first(where: { $0.id == entry.id }) : nil
            } catch { failed = true }
        }
    }

    private func reload() {
        saving = true
        Task {
            defer { saving = false }
            lastChecked = nil
            do { updated(try await journal.read(scope)) }
            catch { failed = true }
        }
    }
}

/// This view works entirely from the dated entries, including when the public table is unavailable.
struct SavedChecklistView: View {
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    @State var checklist: DailyGuide.Checklist
    var sample = false
    var updated: (PlayGoals) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss
    @State private var catalogue: DailyGuide?
    private var gameLanguage: GameLanguage { .selected }

    private func title(_ entry: DailyGuide.Entry) -> String {
        catalogue?.playerTitle(entry, gameLanguage: gameLanguage)
            ?? DailyGuide.unconfirmedTaskLabel(entry.title, gameLanguage: gameLanguage)
    }

    private func action(_ entry: DailyGuide.Entry) -> String {
        catalogue?.playerAction(entry, gameLanguage: gameLanguage)
            ?? DailyGuide.unconfirmedTaskLabel(entry.action, gameLanguage: gameLanguage)
    }

    @State private var saving = false
    @State private var clearing = false
    @State private var failed = false
    @State private var adding = false

    var body: some View {
        let now = Date.now
        let current = checklist.currentOpen(at: now)
        let old = checklist.entries.filter { checklist.needsRecheck($0, at: now) }
        let checked = checklist.entries.filter { checklist.completed.contains($0.id) && !checklist.needsRecheck($0, at: now) }
        GuidePage(.daily, title: "Saved checklist") {
            Section {
                Text(checklist.advice(at: now, language: .player, catalogue: catalogue, gameLanguage: gameLanguage)
                     ?? String(localized: "All selected tasks are checked off.")).font(.headline)
                Text("Saved \(checklist.savedAt.formatted())").foregroundStyle(.secondary)
                if let notice = checklist.offlineNotice(copy: .player) { Text(notice).font(.footnote) }
                if scope.role != nil {
                    NavigationLink("Plan before reset") { BeforeResetView(journal: journal, scope: scope, sample: sample) }
                }
                if let footprints = Snowfall.Footprints(current, savedAt: checklist.savedAt) {
                    NavigationLink("Compare unchecked Footprints") {
                        SnowfallView(journal: journal, scope: scope, sample: sample, footprints: footprints)
                    }
                }
            } footer: {
                Text("Check your boards after a reset. These checkmarks only change this plan.")
            }
            ForEach(current) { activity in
                GuideSection(activity.tasks.first.map(action) ?? activity.action) {
                    ForEach(activity.tasks) { entry in row(entry, done: false) }
                }
            }
            if !old.isEmpty {
                GuideSection("Check in game") {
                    ForEach(old) { entry in row(entry, done: checklist.completed.contains(entry.id), recheck: true) }
                }
            }
            if !checked.isEmpty {
                GuideSection("Checked off") {
                    ForEach(checked) { entry in
                        row(entry, done: true)
                    }
                }
            }
            Button("Clear checklist", role: .destructive) { clearing = true }
                .confirmationDialog("Remove these tasks and checkmarks?", isPresented: $clearing, titleVisibility: .visible) {
                    Button("Clear checklist", role: .destructive) { apply(nil) }
                }
        }
        .disabled(saving)
        .toolbar {
            Button("Add by name") { adding = true }
                .disabled(saving)
        }
        .sheet(isPresented: $adding, onDismiss: readAgain) {
            TaskByNameForm(journal: journal, scope: scope, checklist: checklist, observation: nil)
        }
        .task(id: gameLanguage) {
            catalogue = try? await DailyGuide.displayCatalogue(gameLanguage: gameLanguage)
        }
        .alert("Couldn’t update these tasks", isPresented: $failed) {
            Button("Back to plan") { dismiss() }
        } message: { Text("Reopen the checklist to see the latest saved selection.") }
    }

    private func row(_ entry: DailyGuide.Entry, done: Bool, recheck: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(entry.label(copy: .player, title: title(entry)))
            if !entry.note.isEmpty { Text("Saved board note: “\(entry.note)”").font(.footnote).foregroundStyle(.secondary) }
            if !entry.prizes.isEmpty { Text("Saved board rewards: “\(entry.prizes)”").font(.footnote).foregroundStyle(.secondary) }
            if recheck {
                let reported = checklist.lastReported(entry).formatted(
                    Date.FormatStyle(date: .numeric, time: .shortened).locale(PlayerLanguage.locale))
                Text(done ? String(localized: "Previously checked off · \(reported)", locale: PlayerLanguage.locale) : String(localized: "Previously open · \(reported)", locale: PlayerLanguage.locale))
                    .font(.footnote).foregroundStyle(.secondary)
                Text(action(entry)).foregroundStyle(.secondary)
                HStack {
                    checkButton(String(localized: "Confirm open"), entry: entry, done: false)
                    checkButton(String(localized: "Mark done"), entry: entry, done: true)
                }
            } else {
                if done { Text(action(entry)).foregroundStyle(.secondary) }
                if checklist.lastReported(entry) != checklist.savedAt {
                    Text("Confirmed \(checklist.lastReported(entry).formatted())")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                checkButton(done ? String(localized: "Reopen") : String(localized: "Mark done"), entry: entry, done: !done)
            }
        }
        .swipeActions(allowsFullSwipe: false) {
            Button("Remove", role: .destructive) { apply(checklist.removing(entry.id)) }
        }
    }

    private func checkButton(_ title: String, entry: DailyGuide.Entry, done: Bool) -> some View {
        Button(title) { apply(checklist.changing(entry.id, done: done)) }
            .buttonStyle(.borderless)
            .accessibilityLabel("\(title) \(entry.label(copy: .player, title: self.title(entry)))")
    }

    /// A task added by name is in the plan once the form is gone.
    private func readAgain() {
        Task {
            do {
                let plan = try await journal.read(scope)
                if let next = plan.checklist { checklist = next }
                updated(plan)
            } catch { failed = true }
        }
    }

    private func apply(_ next: DailyGuide.Checklist?) {
        saving = true
        Task {
            defer { saving = false }
            do {
                let plan = try await journal.saveChecklist(next, replacing: checklist, in: scope)
                if let next { checklist = next } else { dismiss() }
                updated(plan)
            } catch { failed = true }
        }
    }
}

/// Check the open planet’s next deadlines through the same local operation Sprout uses.
struct BeforeResetView: View {
    @Environment(\.gameNames) private var gameNames
    private struct Options: Encodable, Equatable {
        struct Clock: Encodable, Equatable {
            let gameServer: String?
            let nextResetAt: String?
            let gameDate: String?
        }

        struct Snow: Encodable, Equatable {
            let snowOnGround: Bool?
            let buildingUnlocked: Bool?
            let builtThisGameDay: Int?
            let snowmenPlaced: Int?
            let freePlacements: Int?
        }

        let clock: Clock
        let minutes: Int?
        let returnAt: String?
        let snow: Snow?
        let homeOnly: Bool
        let keep: [String: Int]

        func json() throws -> String {
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            return String(decoding: try encoder.encode(self), as: UTF8.self)
        }
    }

    private struct Check {
        let id = UUID()
        let options: Options
    }

    private struct Result {
        let options: Options
        let answer: LocalPlanetSession.Reply
        let checkedAt: Date
    }

    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    @State private var server: BeforeResetGuide.Server?
    @State private var overrideReset = false
    @State private var reset = Date.now.addingTimeInterval(3600)
    @State private var gameDate = ""
    @State private var minutes = ""
    @State private var compareReturnTime = false
    @State private var returnAt = Date.now.addingTimeInterval(3600)
    @State private var includeSnow = false
    @State private var snowOnGround: Bool?
    @State private var snowUnlocked: Bool?
    @State private var snowBuilt = ""
    @State private var snowPlaced = ""
    @State private var snowFree = ""
    @State private var homeOnly = false
    @State private var bag: [BagCrop] = []
    @State private var keep: [String: String] = [:]
    @State private var check: Check?
    @State private var result: Result?
    @State private var problem: String?

    init(journal: PlayGoalJournal, scope: PlayGoalScope, sample: Bool) {
        self.journal = journal
        self.scope = scope
        self.sample = sample
    }

    private var date: String { gameDate.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var clockValid: Bool {
        (server != nil || date.isEmpty || NeighborGuide.BirthdayCalendar.gameDate(date) != nil) &&
        (minutes.isEmpty || Int(minutes).map { (1...1440).contains($0) } == true) &&
        (!compareReturnTime || returnAt > Date.now)
    }
    private var snowValid: Bool { !includeSnow || [snowBuilt, snowPlaced, snowFree].allSatisfy(Self.isOptionalCount) }
    private var keepValid: Bool { keep.values.allSatisfy(Self.isOptionalCount) }

    private var options: Options? {
        guard clockValid, snowValid, keepValid else { return nil }
        let clock = Options.Clock(gameServer: server?.rawValue, nextResetAt: overrideReset ? PlanetReading.exportTimestamp(reset) : nil,
                                  gameDate: server == nil && !date.isEmpty ? date : nil)
        let snow = includeSnow ? Options.Snow(snowOnGround: snowOnGround, buildingUnlocked: snowUnlocked,
                                              builtThisGameDay: Int(snowBuilt), snowmenPlaced: Int(snowPlaced),
                                              freePlacements: Int(snowFree)) : nil
        let reserves = keep.compactMapValues { Int($0) }.filter { $0.value > 0 }
        return Options(clock: clock, minutes: Int(minutes),
                       returnAt: compareReturnTime ? PlanetReading.exportTimestamp(returnAt) : nil,
                       snow: snow, homeOnly: homeOnly, keep: reserves)
    }

    var body: some View {
        GuidePage(.daily, title: "Plan before reset") {
            Group {
                clockOptions
                snowOptions
                marketOptions
            }.disabled(check != nil)
            if check != nil {
                ProgressView("Checking the journal, bids and calendar…")
                Button("Stop check") { check = nil }
            } else {
                Button("Check what to do before reset", action: start).disabled(options == nil)
            }
            if let problem { Text(problem) }
            if let result, result.options == options {
                GuideSection("Before reset") {
                    Text("Checked \(result.checkedAt.formatted())").font(.footnote).foregroundStyle(.secondary)
                    if let end = result.answer.nextPriceChange {
                        TimelineView(.explicit([Date.now, end].sorted())) { context in
                            if max(context.date, Date.now) >= end {
                                Text("The quoted bid has expired. Check current bids before selling.").font(.headline)
                            } else {
                                Text("The quoted bid ends \(end.formatted()).")
                            }
                        }
                    }
                    ForEach(Array(result.answer.text.components(separatedBy: "\n\n").enumerated()), id: \.offset) { _, paragraph in
                        Text(paragraph).textSelection(.enabled)
                    }
                    if !sample {
                        NavigationLink("Open Home crop bids") { HomeShopView(receivesReminders: false) }
                    }
                }
            }
        }
        .onAppear { if !sample { server = server ?? GameServerChoice.saved(for: scope) } }
        .onChange(of: server) { if !sample { GameServerChoice.save($0, for: scope) } }
        .scrollDismissesKeyboard(.immediately)
        .task {
            guard let plan = try? await journal.read(scope), !Task.isCancelled else { return }
            bag = plan.cropBag
            if let sale = try? await CatalogueReader.shared.marketSalePlan(plan), !Task.isCancelled {
                bag = sale.cropBag
            }
        }
        .task(id: check?.id) { await run() }
    }

    private var clockOptions: some View {
        Section {
            Picker("Server", selection: $server) {
                Text("Unknown").tag(BeforeResetGuide.Server?.none)
                ForEach(BeforeResetGuide.Server.allCases, id: \.self) { server in
                    Text(server.title()).tag(Optional(server))
                }
            }
            Toggle("Use the reset time shown in game", isOn: $overrideReset)
            if overrideReset { DatePicker("Next reset (local time)", selection: $reset) }
            if server == nil {
                TextField("Game date (YYYY-MM-DD, optional)", text: $gameDate).keyboardType(.numbersAndPunctuation)
            }
            TextField("Minutes available (optional)", text: $minutes).keyboardType(.numberPad)
            Toggle("Compare deadlines with my return time", isOn: $compareReturnTime)
            if compareReturnTime {
                DatePicker("Next return (local time)", selection: $returnAt, in: Date.now...)
                    .accessibilityIdentifier("before-reset-return")
                Text("A deadline shows when time runs out. Check in game whether the task, item, or reward is still available.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if compareReturnTime && returnAt <= Date.now {
                Text("Choose a future return time or turn off this option.").font(.footnote)
            } else if !clockValid {
                Text("Use 1–1,440 minutes and a game date like 2026-12-27, or leave them blank.").font(.footnote)
            }
        } header: {
            GuideHeading("Game clock")
        } footer: {
            if server == nil {
                Text("Enter the date shown in game to see featured crops. To see the rotation in local time, choose your server.")
            }
        }
    }

    private var snowOptions: some View {
        GuideSection("Snowman rewards") {
            Toggle("Check snowman rewards", isOn: $includeSnow)
            if includeSnow {
                reportedCondition(String(localized: "Snow on the ground"), value: $snowOnGround)
                reportedCondition(String(localized: "Building unlocked"), value: $snowUnlocked)
                TextField("Snowmen built this game day", text: $snowBuilt).keyboardType(.numberPad)
                TextField("Snowmen already placed", text: $snowPlaced).keyboardType(.numberPad)
                TextField("Free placement spaces (if known)", text: $snowFree).keyboardType(.numberPad)
                Text("Use what you can confirm now. Built today and placed are separate counts.")
                    .font(.footnote).foregroundStyle(.secondary)
                if !snowValid {
                    Text("Enter whole counts of zero or more, or leave them blank.").font(.footnote)
                }
            }
        }
    }

    private var marketOptions: some View {
        GuideSection("Saved crop bids") {
            Toggle("Home bids only", isOn: $homeOnly)
            if !bag.isEmpty {
                DisclosureGroup("Keep crops from my bag") {
                    ForEach(bag) { stack in
                        LabeledContent(gameNames.playerStack(stack)) {
                            TextField("Quantity to keep", text: Binding(get: { keep[stack.itemID, default: ""] },
                                                                         set: { keep[stack.itemID] = $0 }))
                                .keyboardType(.numberPad).multilineTextAlignment(.trailing)
                                .accessibilityLabel("Quantity of \(gameNames.playerStack(stack)) to keep")
                        }
                    }
                    Text("Set a minimum to keep. The plan also protects open recipe and gift goals.")
                        .font(.footnote).foregroundStyle(.secondary)
                    if !keepValid { Text("Enter whole crop counts of zero or more, or leave them blank.").font(.footnote) }
                }
            }
        }
    }

    private func reportedCondition(_ label: String, value: Binding<Bool?>) -> some View {
        Picker(label, selection: value) {
            Text("Unknown").tag(nil as Bool?)
            Text("Yes").tag(true as Bool?)
            Text("No").tag(false as Bool?)
        }
    }

    private static func isOptionalCount(_ text: String) -> Bool {
        text.isEmpty || (Int(text) ?? -1) >= 0
    }

    private func start() {
        guard let options else { return }
        result = nil
        problem = nil
        check = Check(options: options)
    }

    private func run() async {
        guard let current = check else { return }
        defer { if check?.id == current.id { check = nil } }
        do {
            let answer = try await plan(using: current.options)
            guard !Task.isCancelled, check?.id == current.id else { return }
            result = Result(options: current.options, answer: answer, checkedAt: .now)
        } catch {
            guard !Task.isCancelled, check?.id == current.id else { return }
            problem = PlayerError.message(error, fallback: "Couldn’t check the plan. Try again with the same details.")
        }
    }

    private func plan(using options: Options) async throws -> LocalPlanetSession.Reply {
        let arguments = try options.json()
        let shop = sample ? try HomeShopReading.bundledSample() : nil
        let readings = sample ? [] : try await DeviceJournal.savedReadings(in: scope)
        let session = try await LocalPlanetSession.open(in: scope, readings: readings, goals: journal, homeShop: shop,
                                                       samplePrices: sample, shopJournal: sample ? nil : .appDisplay,
                                                       priceNoticeSettings: { await PriceWatchAlerts.settings() },
                                                       resetAdviceLanguage: .player)
        do {
            let catalogue = try await session.catalogue()
            let answer = try await catalogue.reply("plan_before_reset", argumentsJSON: arguments)
            await session.close()
            return answer
        } catch {
            await session.close()
            throw error
        }
    }
}
