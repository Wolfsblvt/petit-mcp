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
        GameServerChoice.saved(for: scope) ?? scope.role.flatMap { BeforeResetGuide.Server(region: $0.server) }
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
                    if !sample, let server { Text("\(server.displayName) game time").font(.footnote) }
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
                    ? try CropCareView.sampleSeeds().samplePlantingComparison()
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
