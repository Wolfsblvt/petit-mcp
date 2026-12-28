import PlanetCore
import SwiftUI

/// Prepare a departure with the player's current chart and crew choices.
struct VoyagePlanView: View {
    let context: TonightContext
    @Environment(\.gameNames) private var gameNames
    @State private var guide = VoyageGuide(islets: nil, skills: nil)
    @State private var visit: TonightVisit?
    @State private var answer: VoyageGuide.Tonight?
    @State private var failure: String?
    @State private var attempt = 0
    @State private var season: CreatureGuide.Season?
    @State private var weather: CreatureGuide.Weather?
    @State private var hour: Int? = 22
    @FocusState private var typing: Bool
    @State private var unlocked: Bool?
    @State private var anchors = ""
    @State private var landings = "1"
    @State private var distinctLandings = ""
    @State private var zone = ""
    @State private var destination = ""
    @State private var dockable = ""
    @State private var companions = ""
    @State private var crewChecked = false
    @State private var skill: VoyageGuide.Skill?

    var body: some View {
        GuidePage(.voyage, title: "Starsea voyage") {
            if context.sample { Text("Sample planet · fictional islets and crew").font(.footnote) }
            if let notice = visit?.notice { Text(notice).font(.footnote) }
            if let error = reportError {
                Text(error)
            } else if let failure {
                Text(failure)
                Button("Try again") { attempt += 1 }
            } else if let answer {
                choices(answer)
            } else {
                ProgressView("Checking the map and skills…")
            }
            GuideSection("Departure") {
                Picker("Voyage unlocked?", selection: $unlocked) {
                    Text("Unsure").tag(Bool?.none)
                    Text("Yes").tag(Optional(true))
                    Text("No").tag(Optional(false))
                }
                number(String(localized: "Star Anchors on hand"), value: $anchors)
                number(String(localized: "Planned dockings"), value: $landings)
            }
            GuideSection("In your game tonight") {
                Picker("In-game hour", selection: $hour) {
                    Text("Unsure").tag(Int?.none)
                    ForEach(0..<24, id: \.self) { Text("\($0):00").tag(Optional($0)) }
                }
                Picker("Season", selection: $season) {
                    Text("Unsure").tag(CreatureGuide.Season?.none)
                    ForEach(CreatureGuide.Season.allCases, id: \.self) { Text($0.displayTitle).tag(Optional($0)) }
                }
                Picker("Weather", selection: $weather) {
                    Text("Unsure").tag(CreatureGuide.Weather?.none)
                    ForEach(CreatureGuide.Weather.allCases, id: \.self) { Text($0.displayTitle).tag(Optional($0)) }
                }
            }
            Section {
                Picker("Current chart zone", selection: $zone) {
                    Text("Unsure").tag("")
                    ForEach(guide.zones) { Text($0.displayTitle(gameLanguage: gameNames.language)).tag($0.id) }
                }
                TextField("Islet, resource, creature or Neighbor", text: $destination)
                TextField("Islets you can dock at", text: $dockable)
                if !zone.isEmpty { number(String(localized: "Different islets already visited"), value: $distinctLandings) }
            } header: {
                GuideHeading("Chart")
            } footer: {
                Text("Separate dockable islets with commas. Leave blank if you’re unsure. Your entries stay on this device.")
            }
            Section {
                Picker("Gathering skill", selection: $skill) {
                    Text("Use the islet type").tag(VoyageGuide.Skill?.none)
                    ForEach(VoyageGuide.Skill.allCases, id: \.self) { Text($0.displayTitle).tag(Optional($0)) }
                }
                TextField("Selectable Neighbor names", text: $companions)
                if companions.isEmpty { Toggle("I checked and have no crew", isOn: $crewChecked) }
            } header: {
                GuideHeading("Crew")
            } footer: {
                Text("Separate names with commas. Leave this blank if you’re unsure who can come.")
            }
            if let plan = answer?.plan {
                if let skill = plan.skill {
                    GuideSection(plan.crewIsReported ? String(localized: "\(skill.displayTitle) crew", locale: PlayerLanguage.locale) : String(localized: "\(skill.displayTitle) talents to check", locale: PlayerLanguage.locale)) {
                        if let place = plan.crewFor { Text(place).font(.subheadline) }
                        if !plan.crew.isEmpty { Text("Suggested crew · \(plan.crew.map(\.name).formatted(.list(type: .and).locale(PlayerLanguage.locale)))") }
                        ForEach(plan.companions) { person in
                            Text("\(person.name) · \(person.displayRating ?? String(localized: "Skill not listed"))")
                        }
                        if !plan.unmatchedCompanions.isEmpty {
                            Text("Check the crew picker for \(plan.unmatchedCompanions.formatted(.list(type: .and).locale(PlayerLanguage.locale))).")
                        } else if plan.companions.isEmpty {
                            Text("No matching selectable crew is listed for this skill.")
                        }
                    }
                }
                let stops = answer?.chartStops ?? []
                if !stops.isEmpty {
                    GuideSection("Islets to check") {
                        ForEach(stops.prefix(6)) { stop in isletRow(stop) }
                        if stops.count > 6 {
                            Text("Showing 6 of \(stops.count). Enter the name or resource to narrow the list.")
                        }
                    }
                } else if guide.isletsAvailable, !dockable.isEmpty {
                    Text("Check the listed islet names against your chart and zone.")
                }
            }
            if visit != nil && (!guide.isletsAvailable || !guide.skillsAvailable) {
                Text("Part of the public catalogue is unavailable. Use the voyage chart to check unconfirmed details.")
            }
            Section {
                Text("Allow one Star Anchor per docking, including a return to the same islet. Published tiers describe islet variants.")
                if !context.sample {
                    Link("Voyage preparation", destination: VoyageGuide.preparation)
                    Link("Miracle Parade · Starsea map", destination: VoyageGuide.map)
                    Link("Miracle Parade · Companion skills", destination: VoyageGuide.skillsSource)
                }
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Done") { typing = false } }
        }
        .scrollDismissesKeyboard(.immediately)
        .onChange(of: zone) { _ in distinctLandings = "" }
        .task(id: [gameNames.code, String(attempt)]) { await load() }
        .task(id: report) { await planTrip() }
        .refreshable { await load() }
    }

    private var reportError: String? {
        if case .failure(let error) = input { return PlayerError.message(error, fallback: "Couldn’t check this voyage. Check the details and try again.") }
        return nil
    }

    private var report: VoyageGuide.Report? { try? input.get() }

    private var input: Result<VoyageGuide.Report, Error> {
        Result {
            let names = split(companions)
            let access = split(dockable)
            return try VoyageGuide.Report(voyageUnlocked: unlocked, anchors: count(anchors),
                plannedLandings: count(landings), zone: zone.isEmpty ? nil : zone,
                destination: splitQuery(destination), dockableIslets: access.isEmpty ? nil : access,
                distinctLandings: zone.isEmpty ? nil : count(distinctLandings),
                companions: names.isEmpty && !crewChecked ? nil : names, skill: skill,
                season: season, weather: weather, planetHour: hour)
        }
    }

    @ViewBuilder private func choices(_ answer: VoyageGuide.Tonight) -> some View {
        GuideSection("Your next move") {
            GuideAnswer(answer.plan.anchorSummary(language: .player))
            ForEach(answer.plan.actions.indices, id: \.self) { Text(answer.plan.actions[$0]) }
            ForEach(guide.notices, id: \.self) { Text($0.withPlainDates).font(.footnote) }
        }
        ForEach(answer.choices.indices, id: \.self) { index in
            let choice = answer.choices[index]
            let stop = choice.destination
            GuideSection(index == 0 ? String(localized: "First choice") : String(localized: "Alternative")) {
                Text(stop.islet.displayName).font(.headline)
                Text("\(stop.islet.zone.displayTitle(gameLanguage: gameNames.language)) · \(stop.access.title(language: .player))")
                if let end = stop.seasonEnd { Text("Season ends \(end.formatted()).") }
                ForEach(choice.reasons.indices, id: \.self) { Text(choice.reasons[$0].withPlainDates) }
                Text("Bring one Star Anchor, \(choice.bring) and free bag space.").font(.subheadline.bold())
                if destination != stop.islet.displayName {
                    Button("Plan this stop") { destination = stop.islet.displayName }
                        .buttonStyle(.borderless)
                }
            }
        }
        Section {
            ForEach(answer.warnings.indices, id: \.self) { Text(answer.warnings[$0].withPlainDates) }
            Text("Listed finds are leads. Unmarked creatures and uncounted stacks are unknown.").font(.footnote)
        }
    }

    private func isletRow(_ stop: VoyageGuide.Destination) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(stop.islet.displayName).font(.headline)
            Text("\(stop.islet.zone.displayTitle(gameLanguage: gameNames.language)) · \(stop.access.title(language: .player))")
            if let unlock = stop.islet.unlock { Text(unlock) }
            if let end = stop.seasonEnd { Text("Season ends \(end.formatted()).") }
            if let tiers = stop.islet.tiers { Text("Published tiers · \(tiers)") }
            if !stop.islet.specialties.isEmpty { Text("Specialties · \(stop.islet.specialties.map(\.title).formatted(.list(type: .and).locale(PlayerLanguage.locale)))") }
            if !stop.islet.creatures.isEmpty { Text("Featured creatures · \(stop.islet.creatures.map(\.title).formatted(.list(type: .and).locale(PlayerLanguage.locale)))") }
            if !stop.islet.encounters.isEmpty { Text("Encounter leads · \(stop.islet.encounters.map(\.title).formatted(.list(type: .and).locale(PlayerLanguage.locale)))") }
            if destination != stop.islet.displayName {
                Button("Plan this stop") {
                    destination = stop.islet.displayName
                }
                .buttonStyle(.borderless)
            }
        }
    }

    private func number(_ title: String, value: Binding<String>) -> some View {
        NumberField(title: title, text: value, typing: $typing)
    }

    private func splitQuery(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func split(_ value: String) -> [String] {
        value.split(separator: ",").compactMap { splitQuery(String($0)) }
    }

    private func count(_ value: String) throws -> Int? {
        guard let value = splitQuery(value) else { return nil }
        guard let count = Int(value), count >= 0 else { throw VoyageGuide.InvalidReport.inputs }
        return count
    }

    private func load() async {
        answer = nil
        visit = nil
        failure = nil
        do {
            let opened = try await context.open()
            let map = try await VoyageGuide.load(using: opened.reader, language: gameNames.code)
            try Task.checkCancellation()
            visit = opened
            guide = map
            await planTrip()
        } catch {
            if !Task.isCancelled { failure = PlayerError.message(error, fallback: "Couldn’t open the voyage guide. Try again when you’re online.") }
        }
    }

    private func planTrip() async {
        answer = nil
        guard let visit, let report else { return }
        failure = nil
        do {
            try await Task.sleep(for: .milliseconds(300))
            let result = try await guide.tonight(report, saved: visit.plan, reader: visit.reader,
                                                language: gameNames.code, at: .now,
                                                home: HomeGalaxy(plan: visit.plan, readings: context.readings), prose: .player)
            try Task.checkCancellation()
            if report == self.report { answer = result }
        } catch {
            if !Task.isCancelled, report == self.report { failure = PlayerError.message(error, fallback: "Couldn’t work out this route. Check the voyage details and try again.") }
        }
    }
}
