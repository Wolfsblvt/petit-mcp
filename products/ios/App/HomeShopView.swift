import PlanetCore
import SwiftUI
import UniformTypeIdentifiers
import UIKit

extension HomeShopReading {
    static func forJournal(sample: Bool) async throws -> Self? {
        if sample { return try bundledSample() }
        return try await HomeShopJournal.device.read()
    }

    static func bundledSample() throws -> Self {
        guard let url = Bundle.main.url(forResource: "sample-shop", withExtension: "json") else { throw CocoaError(.fileNoSuchFile) }
        return try HomeShopJournal.latestDisplay(in: Data(contentsOf: url))
    }
}

/// Keep the copy action beside the recommendation that selected its destination.
struct MarketAdviceView: View {
    let advice: MarketAdvice
    @State private var copiedCode: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(advice.text).textSelection(.enabled)
            if let code = advice.visitCode {
                Button(copiedCode == code ? "Star Code copied" : "Copy Star Code") {
                    UIPasteboard.general.string = code
                    copiedCode = code
                }
                .buttonStyle(.borderless)
                .accessibilityValue(code)
            }
        }
        .onChange(of: advice.visitCode) { _ in copiedCode = nil }
    }
}

struct HomeShopView: View {
    private let journal: HomeShopJournal = {
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-ReviewSampleBoard") {
            return HomeShopJournal(file: URL.temporaryDirectory.appendingPathComponent("review-sample-shop.json"))
        }
        #endif
        return .device
    }()
    @State private var reading: HomeShopReading?
    @State private var picking = false
    @State private var connecting = false
    @State private var opening = false
    @State private var failure: String?
    @State private var quantity = ""
    @State private var sample: HomeShopReading?
    @State private var practice = PlayGoalJournal()

    var body: some View {
        List {
            if let reading = reading ?? sample {
                let boardOnly = reading.boardOnlyCrops
                Section(sample == nil ? "Starmigo home shop" : "Sample shop · synthetic bids") {
                    NavigationLink("Compare my harvest") {
                        HarvestView(reading: reading, sample: sample != nil)
                    }
                    NavigationLink("Price watches") {
                        PriceWatchesView(reading: reading, journal: sample == nil ? .device : practice, sample: sample != nil)
                    }
                    LabeledContent("Observed", value: reading.observedAt.formatted())
                    if sample != nil {
                        Text("Sample comparison at the time of this reading")
                    } else {
                        TimelineView(.explicit(([Date.now, reading.observedAt] + [reading.endsAt].compactMap { $0 }).sorted())) { context in
                            Text(reading.period(at: context.date))
                        }
                    }
                    if let end = reading.endsAt { LabeledContent("Period ends", value: end.formatted()) }
                    if let board = reading.board {
                        LabeledContent("Crop board", value: "\(board.rowsSeen) listings")
                        LabeledContent("Board observed", value: board.observedAt.formatted())
                        DisclosureGroup("Listed buyer codes") {
                            BuyerListings(board: board)
                        }
                    }
                }
                if sample == nil {
                    ShopPeriodReminderView(reading: reading)
                        .id(reading.observedAt)
                }
                Section("Crop bids") {
                    if reading.bids.isEmpty { Text("No crops were listed at home.") }
                    if !reading.bids.isEmpty || !boardOnly.isEmpty {
                        TextField("Units of one crop (optional)", text: $quantity).keyboardType(.numberPad)
                        if !quantity.isEmpty && (Int(quantity) ?? 0) <= 0 { Text("Enter a positive whole number.").font(.footnote) }
                    }
                    ForEach(Array(reading.bids.enumerated()), id: \.offset) { _, bid in
                        VStack(alignment: .leading) {
                            LabeledContent(bid.label, value: reading.price(for: bid, units: Int(quantity)))
                            if let id = bid.itemID { Text("Item " + id).font(.caption).foregroundStyle(.secondary) }
                            comparison(for: bid, in: reading)
                        }
                    }
                }
                if !boardOnly.isEmpty {
                    Section("On the board only") {
                        ForEach(boardOnly, id: \.itemID) { crop in
                            VStack(alignment: .leading) {
                                Text(crop.label)
                                if crop.name != nil, let id = crop.itemID {
                                    Text("Item " + id).font(.caption).foregroundStyle(.secondary)
                                }
                                comparison(for: crop, in: reading)
                            }
                        }
                    }
                }
            }
            Section {
                Button("Open Starmigo shop") { connecting = true }
                    .disabled(opening)
                Button(reading == nil ? "Open shop reading from Files" : "Choose another shop reading") { picking = true }
                    .disabled(opening)
                if reading == nil && sample == nil {
                    Button("Explore a sample shop") {
                        do {
                            sample = try HomeShopReading.bundledSample()
                        } catch { failure = "Couldn’t open the sample shop." }
                    }
                }
                if opening { ProgressView("Opening reading…") }
                if let failure { Text(failure).foregroundStyle(.secondary) }
            } footer: {
                Text("Review the official home shop or open a readings file. Include the crop board to compare buyers from the same visit. Saving replaces the previous display and buyer list. Check availability before traveling. This shop has no planet ID.")
            }
        }
        .navigationTitle("Home crop bids")
        .sheet(isPresented: $connecting) {
            StarmigoShopSheet { display in
                try await journal.save(display)
                reading = display
                sample = nil
                quantity = ""
                failure = nil
            }
        }
        .task {
            do {
#if targetEnvironment(simulator)
                // Exercise current deadlines without importing a live player's shop into the simulator.
                if let fixture = ProcessInfo.processInfo.environment["JOURNAL_TEST_HOME_SHOP"] {
                    reading = try JSONDecoder().decode(HomeShopReading.self, from: Data(fixture.utf8))
                    return
                }
#endif
                reading = try await journal.read()
            }
            catch { failure = "Couldn’t open the saved display. Choose its source file to recover it." }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.json]) { result in
            switch result {
            case .success(let url):
                opening = true
                failure = nil
                Task {
                    defer { opening = false }
                    do {
                        reading = try await journal.importFile(url)
                        sample = nil
                        quantity = ""
                    }
                    catch HomeShopJournal.ImportError.conflictingReadings { failure = "Two displays in the file disagree at the same time. Choose another export." }
                    catch { failure = "Choose a Petit Planet readings export with a dated home crop display." }
                }
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError { failure = "Couldn’t open the selected file." }
            }
        }
    }

    @ViewBuilder
    private func comparison(for bid: HomeShopReading.Bid, in reading: HomeShopReading) -> some View {
        if let board = reading.board {
            TimelineView(.explicit(([Date.now, reading.observedAt, board.observedAt] + [reading.endsAt].compactMap { $0 }).sorted())) { context in
                let asOf = sample == nil ? context.date : max(reading.observedAt, board.observedAt)
                if let advice = reading.boardAdvice(for: bid, units: Int(quantity), at: asOf) {
                    MarketAdviceView(advice: advice).font(.subheadline)
                }
            }
        }
    }
}

private struct PriceWatchesView: View {
    let reading: HomeShopReading
    let journal: PlayGoalJournal
    let sample: Bool
    @State private var targets: [PriceWatch] = []
    @State private var selected = ""
    @State private var minimum = ""
    @State private var busy = false
    @State private var failure: String?
    @FocusState private var typing: Bool

    var body: some View {
        let crops = reading.watchableCrops
        let boundaries = [Date.now, reading.observedAt, reading.endsAt, reading.board?.observedAt].compactMap { $0 }
        List {
            Section {
                if crops.isEmpty { Text("No crops with a market ID in this display.") }
                else {
                    Picker("Crop grade", selection: $selected) {
                        ForEach(crops, id: \.itemID) { bid in
                            if let id = bid.itemID { Text("\(bid.label) [\(id)]").tag(id) }
                        }
                    }
                    TextField("Minimum Dough per unit", text: $minimum).keyboardType(.numberPad).focused($typing)
                    Button(targets.contains { $0.itemID == selected } ? "Update target" : "Watch this price") {
                        guard let value = Int(minimum), value > 0 else { return }
                        change(selected, value)
                    }
                    .disabled(selected.isEmpty || (Int(minimum) ?? 0) <= 0)
                    if !minimum.isEmpty && (Int(minimum) ?? 0) <= 0 { Text("Enter a positive whole number.") }
                }
                if let failure { Text(failure) }
            } footer: {
                Text(sample ? "Practice with sample prices at the time of this reading. These targets stay in the sample." :
                     "Targets belong to the device plan. Open a new reading to check new prices. This screen doesn’t poll the market in the background.")
            }
            if !targets.isEmpty {
                Section("Your targets") {
                    Text("Shop observed " + reading.observedAt.formatted())
                    if let board = reading.board { Text("Board observed " + board.observedAt.formatted()) }
                    TimelineView(.explicit(boundaries.sorted())) { context in
                        let time = sample ? max(reading.observedAt, reading.board?.observedAt ?? reading.observedAt) : context.date
                        ForEach(targets) { watch in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(watch.label).font(.headline)
                                MarketAdviceView(advice: watch.evaluate(reading, at: time).advice)
                                Button("Stop watching " + watch.name) { change(watch.itemID, nil) }
                                    .buttonStyle(.borderless)
                            }
                        }
                    }
                    Text("Confirm the bid in game before travelling.").font(.footnote)
                }
            }
        }
        .disabled(busy)
        .navigationTitle("Price watches")
        .scrollDismissesKeyboard(.immediately)
        .onChange(of: selected) { id in
            minimum = targets.first { $0.itemID == id }.map { String($0.minimum) } ?? ""
        }
        .task {
            do {
                targets = try await journal.read(.personal).watches
                selected = crops.first?.itemID ?? ""
            } catch { failure = "Couldn’t open the device plan." }
        }
    }

    private func change(_ id: String, _ amount: Int?) {
        typing = false
        busy = true
        failure = nil
        Task {
            defer { busy = false }
            do {
                targets = try await journal.setWatch(itemID: id, minimum: amount, display: reading).watches
                if selected == id { minimum = amount.map(String.init) ?? "" }
            } catch { failure = "Couldn’t change this target. Check the grade and try again." }
        }
    }
}

private struct HarvestView: View {
    let reading: HomeShopReading
    let sample: Bool
    @State private var amounts: [String: String] = [:]
    @State private var others: [ExtraCrop] = []
    @FocusState private var editing: Bool

    private struct ExtraCrop: Identifiable {
        let id = UUID()
        var crop = ""
        var amount = ""
    }

    private var choices: [HomeShopReading.Bid] {
        var seen = Set<String>()
        return (reading.bids + reading.boardOnlyCrops).filter { bid in
            guard let key = bid.itemID ?? bid.name, !key.isEmpty else { return false }
            return seen.insert(key).inserted
        }
    }

    var body: some View {
        List {
            Section {
                ForEach(Array(choices.enumerated()), id: \.offset) { _, bid in
                    let key = bid.itemID ?? bid.label
                    HStack {
                        VStack(alignment: .leading) {
                            Text(bid.label)
                            if let id = bid.itemID { Text(id).font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        TextField("Units", text: Binding(get: { amounts[key] ?? "" }, set: { amounts[key] = $0 }))
                            .keyboardType(.numberPad).multilineTextAlignment(.trailing)
                            .accessibilityLabel("Units of \(bid.label)").focused($editing)
                    }
                }
                ForEach($others) { $other in
                    VStack(alignment: .leading) {
                        TextField("Crop name or item ID", text: $other.crop).focused($editing)
                        TextField("Units to sell", text: $other.amount).keyboardType(.numberPad).focused($editing)
                    }
                }.onDelete { others.remove(atOffsets: $0) }
                Button("Add another crop") { others.append(ExtraCrop()) }
            } header: {
                Text(sample ? "Sample harvest" : "My harvest")
            } footer: {
                Text("Enter how many units you want to sell. Leave other crops blank.")
            }
            Section("Where to sell") {
                let entries = choices.compactMap { bid -> HarvestStack? in
                    let key = bid.itemID ?? bid.label
                    guard let text = amounts[key], !text.isEmpty else { return nil }
                    return HarvestStack(crop: key, quantity: Int(text) ?? 0)
                } + others.filter { !$0.crop.isEmpty || !$0.amount.isEmpty }.map {
                    HarvestStack(crop: $0.crop, quantity: Int($0.amount) ?? 0)
                }
                if entries.isEmpty { Text("Enter a quantity to compare home with one buyer visit.") }
                else {
                    let dates = [Date.now, reading.observedAt] + [reading.board?.observedAt, reading.endsAt].compactMap { $0 }
                    TimelineView(.explicit(dates.sorted())) { context in
                        let at = sample ? max(reading.observedAt, reading.board?.observedAt ?? reading.observedAt) : context.date
                        MarketAdviceView(advice: reading.harvestAdvice(entries, at: at))
                    }
                    if sample { Text("Synthetic prices at the time of the sample reading.").font(.footnote) }
                }
            }
        }
        .navigationTitle("Compare my harvest")
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Done") { editing = false } }
        }
    }
}
