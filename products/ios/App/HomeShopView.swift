import PlanetCore
import SwiftUI
import UniformTypeIdentifiers

struct HomeShopView: View {
    @State private var reading: HomeShopReading?
    @State private var picking = false
    @State private var connecting = false
    @State private var opening = false
    @State private var failure: String?
    @State private var quantity = ""
    @State private var sample: HomeShopReading?

    var body: some View {
        List {
            if let reading = reading ?? sample {
                Section(sample == nil ? "Starmigo home shop" : "Sample shop · synthetic bids") {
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
                    }
                }
                Section("Crop bids") {
                    if reading.bids.isEmpty { Text("No crops were listed in this display.") }
                    else {
                        TextField("Units of one crop (optional)", text: $quantity).keyboardType(.numberPad)
                        if !quantity.isEmpty && (Int(quantity) ?? 0) <= 0 { Text("Enter a positive whole number.").font(.footnote) }
                    }
                    ForEach(Array(reading.bids.enumerated()), id: \.offset) { _, bid in
                        VStack(alignment: .leading) {
                            LabeledContent(bid.label, value: reading.price(for: bid, units: Int(quantity)))
                            if let id = bid.itemID { Text("Item " + id).font(.caption).foregroundStyle(.secondary) }
                            if let board = reading.board {
                                TimelineView(.explicit(([Date.now, reading.observedAt, board.observedAt] + [reading.endsAt].compactMap { $0 }).sorted())) { context in
                                    let asOf = sample == nil ? context.date : max(reading.observedAt, board.observedAt)
                                    Text(reading.boardComparison(for: bid, units: Int(quantity), at: asOf) ?? "")
                                        .font(.subheadline).textSelection(.enabled)
                                }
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
                            guard let url = Bundle.main.url(forResource: "sample-shop", withExtension: "json") else { throw CocoaError(.fileNoSuchFile) }
                            sample = try HomeShopJournal.latestDisplay(in: Data(contentsOf: url))
                        } catch { failure = "Couldn’t open the sample shop." }
                    }
                }
                if opening { ProgressView("Opening reading…") }
                if let failure { Text(failure).foregroundStyle(.secondary) }
            } footer: {
                Text("Review and save the official home shop, or open a readings file. A file can include listed buyers from the same visit. Saving a fresh home shop replaces the previous display and its buyer list. Check availability before traveling. This shop has no planet ID.")
            }
        }
        .navigationTitle("Home crop bids")
        .sheet(isPresented: $connecting) {
            StarmigoShopSheet { display in
                try await HomeShopJournal.device.save(display)
                reading = display
                sample = nil
                quantity = ""
                failure = nil
            }
        }
        .task {
            do { reading = try await HomeShopJournal.device.read() }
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
                        reading = try await HomeShopJournal.device.importFile(url)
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
}
