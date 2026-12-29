import PlanetCore
import SwiftUI

struct SnowfallView: View {
    @Environment(\.gameNames) private var gameNames
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    var footprints: Snowfall.Footprints?
    @State private var guide: SnowfallGuide?
    @State private var query = ""
    @State private var neighbor: String?
    @State private var hasTravelPass: Bool?
    @State private var failure: String?
    @State private var attempt = 0

    var body: some View {
        GuidePage(.season, title: "Season of Snowfall") {
            Section {
                Text(Snowfall.period(at: Date(), language: .player))
                DisclosureGroup("Travel Pass timing") {
                    Text(Snowfall.passSales(at: Date(), language: .player))
                    Text(Snowfall.passRequirement(copy: .player))
                }
                if let footprints {
                    Text(footprints.summary(copy: .player))
                    Text(footprints.details).font(.footnote)
                }
                Link("Official event rules", destination: Snowfall.notice)
                if scope.role == nil {
                    Text("Open Season of Snowfall from a planet to save reports.").font(.footnote)
                }
            }
            GuideSection("Move-in invitations") {
                ForEach(Snowfall.neighbors, id: \.self) { name in
                    NavigationLink(guide?.neighborName(name) ?? name) {
                        SnowfallPlan(journal: journal, scope: scope, sample: sample, neighbor: name,
                                     hasTravelPass: $hasTravelPass)
                    }
                }
            }
            if scope.role != nil {
                GuideSection("Keepsake progress") {
                    DisclosureGroup("Reports by Neighbor") {
                        ForEach(Snowfall.neighbors, id: \.self) { name in
                            NavigationLink(guide?.neighborName(name) ?? name) {
                                SnowfallPlan(journal: journal, scope: scope, sample: sample, neighbor: name,
                                             keepsakeReportOnly: true, hasTravelPass: $hasTravelPass)
                            }
                        }
                    }
                }
            }
            Section {
                if let guide {
                    if let notice = guide.offlineNotice(copy: .player) { Text(notice).font(.footnote) }
                    Picker("Neighbor", selection: $neighbor) {
                        Text("All").tag(String?.none)
                        ForEach(Snowfall.neighbors, id: \.self) { name in Text(guide.neighborName(name)).tag(Optional(name)) }
                    }
                    TextField("Find a reward", text: $query)
                    let matches = guide.search(query, neighbor: neighbor)
                    if matches.isEmpty { Text("Try a shorter English name or choose All.") }
                    ForEach(matches) { reward in
                        NavigationLink {
                            SnowfallPlan(journal: journal, scope: scope, sample: sample,
                                         neighbor: reward.neighbor, target: (guide, reward), footprints: footprints,
                                         hasTravelPass: $hasTravelPass)
                        } label: {
                            VStack(alignment: .leading) {
                                Text(reward.title).font(.headline)
                                Text(reward.label(copy: .player)).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if !sample { Link("Miracle Parade · Keepsakes", destination: SnowfallGuide.source) }
                } else if let failure {
                    Text(failure)
                    Button("Try again") { attempt += 1 }
                } else { ProgressView("Opening Keepsakes…") }
            } header: {
                GuideHeading(sample ? String(localized: "Sample Keepsakes") : String(localized: "Neighbor Keepsakes · Miracle Parade"))
            }
        }
        .scrollDismissesKeyboard(.immediately)
        .task(id: [String(attempt), gameNames.code]) {
            failure = nil
            do {
                if sample {
                    guard let file = Bundle.main.url(forResource: "sample-snowfall", withExtension: "json") else {
                        throw CocoaError(.fileNoSuchFile)
                    }
                    guide = try JSONDecoder().decode(SnowfallGuide.self, from: Data(contentsOf: file))
                } else {
                    let result = try await SnowfallGuide.load(language: gameNames.code)
                    try Task.checkCancellation()
                    guide = result
                }
            } catch {
                if !Task.isCancelled { failure = PlayerError.message(error, fallback: "Couldn’t complete this check. Try again.") }
            }
        }
    }
}

private struct SnowfallPlan: View {
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    let neighbor: String
    var target: (SnowfallGuide, SnowfallGuide.Reward)?
    var footprints: Snowfall.Footprints?
    var keepsakeReportOnly = false
    @Binding var hasTravelPass: Bool?
    @State private var completed = ""
    @State private var remaining = ""
    @State private var balance = ""
    @State private var encounters: Int?
    @State private var bond: Int?
    @State private var usingDatedReport = false
    @State private var observedAt = Date()
    @State private var source = SnowfallReport.Source.playerReport
    @State private var reports: [SnowfallReport] = []
    @State private var selectedReport: SnowfallReport?
    @State private var savedPass: Bool?
    @State private var changingReport = false
    @State private var confirmingForget = false
    @State private var reportStatus: String?
    @State private var reportProblem: String?
    @State private var draft: PlayGoal?
    @State private var goalMoment: GoalMoment?
    @State private var saved = false

    private var travelPass: Binding<Bool?> {
        selectedReport == nil ? $hasTravelPass : $savedPass
    }

    private var isKeepsake: Bool { keepsakeReportOnly || target != nil }

    private var malformedKeepsakeCounts: Bool {
        [completed, remaining, balance].contains { !$0.isEmpty && (Int($0) ?? -1) < 0 }
    }

    var body: some View {
        let now = Date()
        GuidePage(.season, title: neighbor) {
            if !reports.isEmpty {
                GuideSection("Saved reports") {
                    if let selectedReport {
                        Text("Opened · \(reportLabel(selectedReport))")
                        Button("Start a new report") {
                            open(nil)
                        }
                        .disabled(changingReport)
                    }
                    DisclosureGroup("Choose a report") {
                        ForEach(reports) { report in
                            Button {
                                open(report)
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(reportLabel(report))
                                    Text(report.evidence(copy: .player).joined(separator: " · "))
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                            .disabled(changingReport || selectedReport == report)
                        }
                    }
                }
            }
            if let (guide, reward) = target {
                let pass = travelPass.wrappedValue
                let access = reward.access(hasTravelPass: pass, at: now, copy: .player)
                Section {
                    Text(reward.title).font(.headline)
                    Text(reward.details(copy: .player))
                    if let notice = guide.offlineNotice(copy: .player) { Text(notice).font(.footnote) }
                    if reward.track == "Travel Pass", scope.role != nil || (Snowfall.start..<Snowfall.end).contains(now) {
                        passPicker
                    }
                    Text(access)
                    if reward.track == "Travel Pass" {
                        Text(Snowfall.passSales(at: now, language: .player)).font(.footnote)
                        if pass == false, (Snowfall.start..<Snowfall.end).contains(now) {
                            let free = guide.freeAlternatives(for: reward).map(\.title)
                            if !free.isEmpty { Text("Free rewards at this stage · \(free.formatted(.list(type: .and).locale(PlayerLanguage.locale)))") }
                        }
                    }
                }
            }
            if isKeepsake {
                keepsakeProgress
                if scope.role != nil { Section { observationTime(at: now) } }
                if malformedKeepsakeCounts {
                    Text("Enter whole numbers starting at zero.")
                } else if !remaining.isEmpty && completed.isEmpty {
                    Text("Include the last completed stage.")
                } else if let (guide, reward) = target {
                    let access = reward.access(hasTravelPass: travelPass.wrappedValue, at: now)
                    let completedStage = Int(completed)
                    let remainingCost = Int(remaining)
                    let available = Int(balance)
                    let result = guide.budget(for: reward, completed: completedStage, remaining: remainingCost,
                                              balance: available, footprints: footprints, at: now)
                    let display = guide.budget(for: reward, completed: completedStage, remaining: remainingCost,
                                               balance: available, footprints: footprints, at: now, copy: .player)
                    let source = sample ? "Sample Keepsakes" : "Miracle Parade"
                    let context = [reward.details, source, access, guide.offlineNotice, footprints?.summary,
                                   footprints?.details, selectedReport?.provenance].compactMap { $0 }
                    resultSection(result, display: display, title: "Check \(reward.title) with \(neighbor)",
                                  context: context.joined(separator: "\n"), at: now)
                    if let footprints {
                        GuideSection("Selected Footprints") {
                            Text(footprints.summary(copy: .player))
                            Text(footprints.details)
                        }
                    }
                }
            } else {
                Section {
                    progress(String(localized: "Starsea encounters"), value: $encounters)
                    progress(String(localized: "Bond level"), value: $bond)
                    observationTime(at: now)
                } footer: { Text(Snowfall.requirements(copy: .player)) }
                let reading = usingDatedReport ? observedAt : nil
                let context = [Snowfall.requirements, reading.map { "\(source.title) · \($0.ISO8601Format())" }]
                    .compactMap { $0 }.joined(separator: "\n")
                let needsTime = selectedReport != nil && reading == nil
                let result = if needsTime {
                    String(localized: "Add the observation time or check your current counts. The saved observation time is unknown.")
                } else {
                    Snowfall.invitation(neighbor, encounters: encounters, bond: bond, observedAt: reading, at: now)
                }
                let display = needsTime ? result : Snowfall.invitation(neighbor, encounters: encounters, bond: bond,
                                                                      observedAt: reading, at: now, copy: .player)
                resultSection(result, display: display,
                              title: String(localized: "Check \(neighbor)’s move-in invitation"), context: context, at: now)
            }
            if scope.role != nil { reportSection }
        }
        .scrollDismissesKeyboard(.immediately)
        .task(id: scope) {
            do { try await refreshReports() }
            catch { reportProblem = PlayerError.message(error, fallback: "Couldn’t complete the change to your Season of Snowfall entry. Check the latest entry before trying again.") }
        }
        .confirmationDialog("Forget this report?", isPresented: $confirmingForget, titleVisibility: .visible) {
            Button("Forget saved report", role: .destructive) {
                if let selectedReport { Task { await forgetReport(selectedReport) } }
            }
        } message: {
            if let selectedReport { Text(reportLabel(selectedReport)) }
        }
        .goalMomentOffer($goalMoment, in: scope)
        .sheet(item: $draft) { item in
            PlayGoalEditor(goal: item, existing: false, journal: journal, scope: scope, sample: sample,
                           onFinish: { goalMoment = $0 },
                           save: { edited in
                               _ = try await journal.save(edited, in: scope)
                               saved = true
                           }, delete: {})
        }
    }

    private var keepsakeProgress: some View {
        Section {
            Group {
                TextField("Last completed stage", text: $completed)
                TextField("Still needed for next stage", text: $remaining)
                TextField("Archiboos on hand", text: $balance)
            }
            .keyboardType(.numberPad)
            if keepsakeReportOnly || (scope.role != nil && target?.1.track != "Travel Pass") {
                passPicker
            }
        } header: {
            GuideHeading("Your progress with \(neighbor)")
        } footer: {
            Text("Leave unknown amounts blank. Use 0 before completing stage one. Both reward tracks share one stage cost.")
        }
    }

    private var passPicker: some View {
        Picker("Travel Pass access", selection: travelPass) {
            Text("Unknown").tag(Bool?.none)
            Text("Travel or Wonder pass").tag(Optional(true))
            Text("No pass").tag(Optional(false))
        }
    }

    private func observationTime(at now: Date) -> some View {
        Group {
            Toggle("Use a dated report", isOn: $usingDatedReport)
            if usingDatedReport {
                DatePicker("Observed on", selection: $observedAt, in: ...now)
            }
        }
    }

    private var reportSection: some View {
        GuideSection("Snowfall report") {
            Picker("Source", selection: $source) {
                ForEach(SnowfallReport.Source.allCases, id: \.self) { source in
                    Text(source.title(copy: .player)).tag(source)
                }
            }
            Button(selectedReport == nil ? String(localized: "Save progress report") : String(localized: "Update saved report")) {
                let report = proposedReport
                let previous = selectedReport
                Task { await saveReport(report, replacing: previous) }
            }
            .disabled(changingReport || !proposedReport.valid || (isKeepsake && malformedKeepsakeCounts))
            if selectedReport != nil {
                Button("Forget saved report", role: .destructive) { confirmingForget = true }
                    .disabled(changingReport)
            }
            if let reportStatus { Text(reportStatus).foregroundStyle(.secondary) }
            if let problem = reportProblem {
                Text(problem)
                Button("Reload saved reports") {
                    Task {
                        do {
                            try await refreshReports()
                            reportProblem = nil
                        } catch { reportProblem = PlayerError.message(error, fallback: "Couldn’t complete the change to your Season of Snowfall entry. Check the latest entry before trying again.") }
                    }
                }
            }
        }
    }

    private var proposedReport: SnowfallReport {
        let previous = selectedReport
        let timestamp = previous?.instant == observedAt ? previous?.observedAt : observedAt.ISO8601Format()
        return SnowfallReport(id: previous?.id ?? UUID(), neighbor: neighbor, source: source,
                              observedAt: usingDatedReport ? timestamp : nil,
                              completedStage: isKeepsake ? Int(completed) : previous?.completedStage,
                              remainingForNextStage: isKeepsake ? Int(remaining) : previous?.remainingForNextStage,
                              availableArchiboos: isKeepsake ? Int(balance) : previous?.availableArchiboos,
                              hasTravelPass: isKeepsake ? travelPass.wrappedValue : previous?.hasTravelPass,
                              starseaEncounters: isKeepsake ? previous?.starseaEncounters : encounters,
                              bondLevel: isKeepsake ? previous?.bondLevel : bond)
    }

    private func reportLabel(_ report: SnowfallReport) -> String {
        let date = report.instant?.formatted(date: .abbreviated, time: .shortened) ?? String(localized: "Time unknown")
        return "\(report.source.title(copy: .player)) · \(date)"
    }

    private func open(_ report: SnowfallReport?) {
        selectedReport = report
        completed = report?.completedStage.map { String($0) } ?? ""
        remaining = report?.remainingForNextStage.map { String($0) } ?? ""
        balance = report?.availableArchiboos.map { String($0) } ?? ""
        encounters = report?.starseaEncounters
        bond = report?.bondLevel
        savedPass = report?.hasTravelPass
        source = report?.source ?? .playerReport
        usingDatedReport = report?.instant != nil
        observedAt = report?.instant ?? Date()
        reportStatus = nil
        reportProblem = nil
    }

    private func refreshReports() async throws {
        guard scope.role != nil else { return }
        let plan = try await journal.read(scope)
        reports = plan.snowfallReports.reversed().filter { report in
            report.neighbor == neighbor && (isKeepsake ? report.hasKeepsakeFacts : report.hasInvitationFacts)
        }
    }

    private func saveReport(_ report: SnowfallReport, replacing previous: SnowfallReport?) async {
        guard !changingReport else { return }
        changingReport = true
        defer { changingReport = false }
        do {
            try await journal.saveSnowfall(report, replacing: previous, in: scope)
            open(report)
            reportStatus = String(localized: "Saved to this planet")
            try await refreshReports()
        } catch { reportProblem = PlayerError.message(error, fallback: "Couldn’t complete the change to your Season of Snowfall entry. Check the latest entry before trying again.") }
    }

    private func forgetReport(_ report: SnowfallReport) async {
        guard !changingReport else { return }
        changingReport = true
        defer { changingReport = false }
        do {
            _ = try await journal.forgetSnowfall(report, in: scope)
            open(nil)
            reportStatus = String(localized: "Report forgotten")
            try await refreshReports()
        } catch { reportProblem = PlayerError.message(error, fallback: "Couldn’t complete the change to your Season of Snowfall entry. Check the latest entry before trying again.") }
    }

    private func progress(_ title: String, value: Binding<Int?>) -> some View {
        Picker(title, selection: value) {
            Text("Unknown").tag(Int?.none)
            Text("0").tag(Optional(0))
            Text("1").tag(Optional(1))
            Text("2 or more").tag(Optional(2))
            if let exact = value.wrappedValue, exact > 2 { Text(String(exact)).tag(Optional(exact)) }
        }
    }

    private func resultSection(_ result: String, display: String, title: String, context: String, at now: Date) -> some View {
        Section {
            Text(display).font(.headline)
            Text(Snowfall.period(at: now, language: .player))
            if let selectedReport {
                Text("Report opened · \(reportLabel(selectedReport)). Check whether these facts still apply.")
                    .font(.footnote)
            }
            if saved {
                Text("Added to your play plan")
            } else {
                Button("Add to play plan") {
                    var goal = PlayGoal(title: title)
                    goal.setNote([context, result, Snowfall.period(at: now), Snowfall.notice.absoluteString].joined(separator: "\n"))
                    draft = goal
                }
            }
        } header: {
            GuideHeading(target == nil ? String(localized: "Next step") : String(localized: "Your estimate"))
        } footer: {
            Text("Check your progress in game. Adding a goal saves this estimate as a note.")
        }
    }
}
