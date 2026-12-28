import PlanetCore
import SwiftUI

/// Prepare a departure with the player's current chart and crew choices.
struct VoyagePlanView: View {
    @State private var guide = VoyageGuide(islets: nil, skills: nil)
    @State private var loading = true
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
        List {
            Section("Departure") {
                Picker("Voyage unlocked?", selection: $unlocked) {
                    Text("Unsure").tag(Bool?.none)
                    Text("Yes").tag(Optional(true))
                    Text("No").tag(Optional(false))
                }
                number("Star Anchors on hand", value: $anchors)
                number("Planned dockings", value: $landings)
            }
            Section {
                Picker("Current chart zone", selection: $zone) {
                    Text("Unsure").tag("")
                    ForEach(guide.zones) { Text($0.title).tag($0.id) }
                }
                TextField("Islet, resource, creature or Neighbor", text: $destination)
                TextField("Islets you can dock at", text: $dockable)
                if !zone.isEmpty { number("Different islets already visited", value: $distinctLandings) }
            } header: {
                Text("Chart")
            } footer: {
                Text("If you list more than one dockable islet, separate the names with commas.")
            }
            Section {
                Picker("Gathering skill", selection: $skill) {
                    Text("Use the islet type").tag(VoyageGuide.Skill?.none)
                    ForEach(VoyageGuide.Skill.allCases, id: \.self) { Text($0.label).tag(Optional($0)) }
                }
                TextField("Selectable Neighbor names", text: $companions)
                if companions.isEmpty { Toggle("I checked and have no crew", isOn: $crewChecked) }
            } header: {
                Text("Crew")
            } footer: {
                Text("Separate names with commas. Leave this blank if you’re unsure who can come.")
            }
            switch result {
            case .success(let plan):
                Section("Your next move") {
                    Text(plan.anchorSummary).font(.headline)
                    ForEach(plan.actions.indices, id: \.self) { Text(plan.actions[$0]) }
                }
                if let skill = plan.skill {
                    Section(plan.crewIsReported ? "\(skill.label) crew" : "\(skill.label) talents to check") {
                        if let place = plan.crewFor { Text(place).font(.subheadline) }
                        if !plan.crew.isEmpty { Text("Suggested crew · " + plan.crew.map(\.name).joined(separator: ", ")) }
                        ForEach(plan.companions) { person in Text("\(person.name) · \(person.rating ?? "Skill not listed")") }
                        if !plan.unmatchedCompanions.isEmpty {
                            Text("Check the crew picker for " + plan.unmatchedCompanions.joined(separator: ", ") + ".")
                        } else if plan.companions.isEmpty {
                            Text("No matching selectable crew is listed for this skill.")
                        }
                    }
                }
                if !plan.destinations.isEmpty {
                    Section("Islets to check") {
                        ForEach(plan.destinations.prefix(6)) { stop in isletRow(stop) }
                        if plan.destinations.count > 6 {
                            Text("Showing 6 of \(plan.destinations.count). Enter the name or resource to narrow the list.")
                        }
                    }
                } else if !loading, guide.isletsAvailable, !destination.isEmpty {
                    Text("No matching islets in the selected catalogue zone.")
                }
            case .failure(let error):
                Text(error.localizedDescription)
            }
            if loading { ProgressView("Opening the map and skills…") }
            else if !guide.isletsAvailable || !guide.skillsAvailable {
                Text("Part of the public catalogue is unavailable. Use the voyage chart to check unconfirmed details.")
            }
            Section {
                Text("Allow one Star Anchor per docking, including a return to the same islet. Published tiers describe islet variants.")
                Link("Voyage preparation", destination: VoyageGuide.preparation)
                Link("Miracle Parade · Starsea map", destination: VoyageGuide.map)
                Link("Miracle Parade · Companion skills", destination: VoyageGuide.skillsSource)
            }
        }
        .navigationTitle("Starsea voyage")
        .scrollDismissesKeyboard(.immediately)
        .onChange(of: zone) { _ in distinctLandings = "" }
        .task { await load() }
        .refreshable { await load() }
    }

    private var result: Result<VoyageGuide.Plan, Error> {
        Result {
            let names = split(companions)
            let access = split(dockable)
            return try guide.plan(.init(voyageUnlocked: unlocked, anchors: count(anchors),
                plannedLandings: count(landings), zone: zone.isEmpty ? nil : zone,
                destination: splitQuery(destination), dockableIslets: access.isEmpty ? nil : access,
                distinctLandings: zone.isEmpty ? nil : count(distinctLandings),
                companions: names.isEmpty && !crewChecked ? nil : names, skill: skill))
        }
    }

    private func isletRow(_ stop: VoyageGuide.Destination) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(stop.islet.name).font(.headline)
            Text(stop.islet.zone.title + " · " + stop.access.label)
            if let unlock = stop.islet.unlock { Text(unlock) }
            if let end = stop.seasonEnd { Text("Season ends \(end.formatted()).") }
            if let tiers = stop.islet.tiers { Text("Published tiers · \(tiers)") }
            if !stop.islet.specialties.isEmpty { Text("Specialties · " + stop.islet.specialties.map(\.title).joined(separator: ", ")) }
            if !stop.islet.creatures.isEmpty { Text("Featured creatures · " + stop.islet.creatures.map(\.title).joined(separator: ", ")) }
            if !stop.islet.encounters.isEmpty { Text("Encounter leads · " + stop.islet.encounters.map(\.title).joined(separator: ", ")) }
            if destination != stop.islet.name {
                Button("Plan this stop") {
                    destination = stop.islet.name
                }
                .buttonStyle(.borderless)
            }
        }
    }

    private func number(_ title: String, value: Binding<String>) -> some View {
        TextField(title, text: value).keyboardType(.numberPad)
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
        loading = true
        defer { loading = false }
        if let latest = try? await VoyageGuide.load() { guide = latest }
    }
}
