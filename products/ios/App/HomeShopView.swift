import PlanetCore
import SwiftUI

extension HomeShopReading.BoardKind {
    /// Board labels for the native interface. The source's board titles also travel through tool results.
    var displayTitle: String {
        switch self {
        case .crops: String(localized: "Crop board")
        case .seeds: String(localized: "Seed board")
        }
    }
}
import UniformTypeIdentifiers
import UIKit

extension HomeShopJournal {
    static let appDisplay: HomeShopJournal = {
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-ReviewSampleBoard") {
            let environment = ProcessInfo.processInfo.environment
            if let fixtureID = environment["JOURNAL_TEST_AUTOMATIC_SHOP_ID"], let id = UUID(uuidString: fixtureID) {
                return HomeShopJournal(file: URL.temporaryDirectory.appendingPathComponent("review-shop-" + id.uuidString + ".json"),
                                       automaticRefreshGrantKey: deviceRefreshGrantKey)
            }
            return HomeShopJournal(file: URL.temporaryDirectory.appendingPathComponent("review-sample-shop.json"))
        }
        #endif
        return .device
    }()
}

extension HomeShopReading {
    static func forJournal(sample: Bool) async throws -> Self? {
        if sample { return try bundledSample() }
        return try await HomeShopJournal.appDisplay.read()
    }

    static func bundledSample() throws -> Self {
        guard let url = Bundle.main.url(forResource: "sample-shop", withExtension: "json") else { throw CocoaError(.fileNoSuchFile) }
        return try HomeShopJournal.latestDisplay(in: Data(contentsOf: url))
    }
}

/// The journal's paper slip. The harvest receipt and the answer cards share it.
enum HarvestSlipPalette {
    static let paper = Color(red: 1, green: 0.96, blue: 0.83)
    static let ink = Color(red: 0.23, green: 0.14, blue: 0.22)
    static let honey = Color(red: 1, green: 0.83, blue: 0.42)
}

/// Keep the copy action beside the recommendation that selected its destination.
struct MarketAdviceView: View {
    let advice: MarketAdvice
    var travel: Binding<SaleTravel>?
    var receipt = false
    @State private var copiedCode: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder private func copyButton(_ code: String, backup: Bool = false) -> some View {
        let title = backup ? String(localized: "Copy backup Star Code") : String(localized: "Copy Star Code")
        let confirmation = backup ? String(localized: "Backup Star Code copied") : String(localized: "Star Code copied")
        let button = Button {
            UIPasteboard.general.string = code
            copiedCode = code
        } label: {
            if receipt && !backup {
                Text(copiedCode == code ? confirmation : title)
                    .foregroundStyle(HarvestSlipPalette.paper)
            } else {
                Text(copiedCode == code ? confirmation : title)
            }
        }
        .accessibilityValue(code)
        if receipt && !backup {
            if #available(iOS 26, *) {
                button.buttonStyle(.glassProminent).tint(HarvestSlipPalette.ink)
            } else {
                button.buttonStyle(.borderedProminent).tint(HarvestSlipPalette.ink)
            }
        } else {
            button.buttonStyle(.borderless)
        }
    }

    private func alternative(_ option: HarvestBreakdown.Alternative) -> some View {
        DisclosureGroup(option.summary) {
            Text(option.details)
                .frame(maxWidth: .infinity, alignment: .leading)
                .font(.subheadline).monospacedDigit().textSelection(.enabled)
            if let code = option.buyer { copyButton(code, backup: true) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let sale = advice.harvest {
                if let total = sale.total {
                    Text(total).font(receipt ? .system(.largeTitle, design: .rounded, weight: .bold) : .title2.bold())
                        .monospacedDigit().textSelection(.enabled)
                        .contentTransition(receipt && !reduceMotion ? .numericText() : .identity)
                        .animation(receipt && !reduceMotion ? .easeOut(duration: 0.18) : nil, value: total)
                }
                Text(sale.headline).font(.headline).textSelection(.enabled)
                Text("Period ends \(sale.endsAt.formatted(.dateTime.day().month(.abbreviated).year().hour().minute().second().locale(PlayerLanguage.locale)))")
                    .font(.subheadline)
            } else {
                Text(advice.text).textSelection(.enabled)
            }
            if let code = advice.visitCode { copyButton(code) }
            if advice.harvest == nil, let code = advice.backupVisitCode { copyButton(code, backup: true) }
            if let sale = advice.harvest {
                ForEach(Array(sale.lines.enumerated()), id: \.offset) { _, line in
                    Divider()
                    VStack(alignment: .leading, spacing: 4) {
                        Text(line.stack).font(.subheadline.weight(.semibold))
                        if let bid = line.bid, let proceeds = line.proceeds {
                            LabeledContent(bid) {
                                Text("\(proceeds) Dough").monospacedDigit().foregroundStyle(.primary)
                            }
                        } else {
                            Text("No confirmed bid")
                        }
                    }
                    .textSelection(.enabled)
                    .accessibilityElement(children: .combine)
                }
                Divider()
                if let comparison = sale.comparison { Text(comparison).font(.subheadline) }
                if let backup = sale.backupBuyer { alternative(backup) }
                if let home = sale.homeAlternative { alternative(home) }
                if let warning = sale.warning { Text(warning).font(.subheadline) }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Starmigo home shop · \(sale.homeTime.formatted())")
                    if let time = sale.boardTime {
                        Text("Crop board · \(sale.listings) listings · \(time.formatted())")
                    }
                }
                .font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if let travel {
                Divider()
                Toggle("Stay home this time", isOn: travel.homeOnly)
                if !travel.wrappedValue.homeOnly {
                    if let code = advice.visitCode {
                        Button("Skip \(code)") { travel.wrappedValue.skipped.insert(code) }
                            .buttonStyle(.borderless)
                    }
                    if !travel.wrappedValue.skipped.isEmpty {
                        let skipped = travel.wrappedValue.skipped.sorted()
                        let list = PlayerLanguage.locale.language.languageCode?.identifier == "en"
                            ? skipped.joined(separator: ", ") : skipped.formatted(.list(type: .and).locale(PlayerLanguage.locale))
                        Text("Skipped · \(list)")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button("Compare all buyers") { travel.wrappedValue.skipped.removeAll() }
                            .buttonStyle(.borderless)
                    }
                }
            }
        }
        .onChange(of: advice.visitCode) { _ in copiedCode = nil }
        .onChange(of: advice.backupVisitCode) { _ in copiedCode = nil }
    }
}

private struct ShopShelvesView: View {
    @Environment(\.gameNames) private var gameNames
    let reading: HomeShopReading
    @State private var query = ""

    var body: some View {
        GuideRoom {
            ForEach(reading.shelfChanges(since: nil, names: gameNames, copy: .player)) { shelf in
                GuideSection(shelf.title(copy: .player)) {
                    if let date = shelf.observedAt {
                        LabeledContent("Latest display", value: date.formatted())
                        if let end = shelf.endsAt { LabeledContent("Shelf refresh", value: end.formatted()) }
                        TimelineView(.explicit([Date.now, date, shelf.endsAt].compactMap { $0 }.sorted())) { context in
                            Text(shelf.period(at: context.date, copy: .player))
                        }
                    }
                    if let date = shelf.previousDate {
                        LabeledContent("Compared with", value: date.formatted())
                    }
                    ForEach(Array(shelf.changes.enumerated()), id: \.offset) { _, change in
                        Text(change).textSelection(.enabled)
                    }
                    if shelf.observedAt != nil {
                        if shelf.listed.isEmpty {
                            Text("No items listed.")
                        } else {
                            DisclosureGroup("Latest listings (\(shelf.listed.count))") {
                                ForEach(Array(shelf.listed.enumerated()), id: \.offset) { _, item in
                                    Text(item).textSelection(.enabled)
                                }
                            }
                        }
                    }
                }
            }
            GuideSection("Seed board") {
                if let board = reading.seedBoard {
                    if let id = board.filterItemID { LabeledContent("Requested item filter", value: id) }
                    TextField("Seed name", text: $query)
                    SeedListings(board: board, query: query)
                } else {
                    Text("To save visit codes, open Starmigo and turn on Include seed board and listed visit codes.")
                }
            }
            Text(HomeShopReading.stockCoverage(copy: .player)).font(.footnote).foregroundStyle(.secondary)
        }
        .navigationTitle("Seeds and goods")
    }
}

struct HomeShopView: View {
    @Environment(\.gameNames) private var gameNames
    @Environment(\.dynamicTypeSize) private var textSize
    private let journal = HomeShopJournal.appDisplay
    private let screenshots: ScreenshotButton?
    private let priceBags: NormalSellPriceBags?
    private let receivesReminders: Bool
    private let title: String
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(HomeShopJournal.deviceRefreshGrantKey) private var automaticGrant: String?
    @ObservedObject private var foregroundMarket = ForegroundMarket.shared
    @State private var reviewedForLiveChecks: UUID?
    private var mayEnableLiveChecks: Bool { reviewedForLiveChecks == foregroundMarket.reviewEligibilityRevision }
    @State private var reading: HomeShopReading?
    @State private var picking = false
    @State private var connecting = false
    @State private var opening = false
    @State private var failure: String?
    @State private var quantity = ""
    @FocusState private var editingQuantity: Bool
    @State private var sample: HomeShopReading?
    @State private var practice = PlayGoalJournal()
    @State private var clearingHistory = false
    @ObservedObject private var requests = JournalRequest.shared
    @State private var reminderEnd: Date?
    @State private var loadingDisplay = true

    init(reminderEnd: Date? = nil, screenshots: ScreenshotButton? = ScreenshotButton(), receivesReminders: Bool = true,
         priceBags: NormalSellPriceBags? = nil, title: String = String(localized: "Home crop bids")) {
        _reminderEnd = State(initialValue: reminderEnd)
        self.title = title
        self.screenshots = screenshots
        self.receivesReminders = receivesReminders
        if let priceBags {
            self.priceBags = priceBags
        } else if let screenshots, let files = screenshots.files, let cards = screenshots.cards {
            self.priceBags = NormalSellPriceBags(planets: screenshots.planets, files: files, cards: cards)
        } else {
            self.priceBags = nil
        }
    }

    private func receiveReminder() {
        // The phone book keeps this page mounted while another room is visible. Its root routes reminders.
        guard receivesReminders, case .shop(let end?) = requests.pending else { return }
        requests.pending = nil
        reminderEnd = end
    }

    private var acceptsAutomaticDisplay: Bool {
        scenePhase == .active && sample == nil && !connecting && !opening && automaticGrant != nil
    }

    var body: some View {
        GuideRoom {
            Section {
                NormalSellPriceLink(bags: priceBags)
            } footer: {
                CropPriceTimes(bags: priceBags)
            }
            if let reminderEnd, !loadingDisplay {
                GuideSection("Your price reminder") {
                    TimelineView(.explicit([Date.now, reminderEnd].sorted())) { context in
                        if context.date < reminderEnd {
                            Text("Saved period ends \(reminderEnd.formatted(.dateTime.locale(PlayerLanguage.locale)))")
                        } else {
                            Text("Saved period ended \(reminderEnd.formatted(.dateTime.locale(PlayerLanguage.locale)))")
                        }
                    }
                    if let reading {
                        if reading.endsAt != reminderEnd {
                            Text("The saved display below doesn’t match the reminder’s deadline.")
                        }
                    } else {
                        Text("No matching display is open. Check the bids in the game.")
                    }
                }
            }
            if let reading = reading ?? sample {
                let boardOnly = reading.boardOnlyCrops
                GuideSection(sample == nil ? String(localized: "Starmigo home shop") : String(localized: "Sample shop · made-up bids")) {
                    NavigationLink("Compare my harvest") {
                        HarvestView(reading: reading, sample: sample != nil, goals: sample == nil ? .device : practice) {
                            self.reading = $0
                        }
                    }
                    NavigationLink("Price watches") {
                        PriceWatchesView(reading: reading, journal: sample == nil ? .device : practice, sample: sample != nil)
                    }
                    NavigationLink("Home price history") {
                        HomePriceHistoryView(reading: reading, journal: sample == nil ? .device : practice, sample: sample != nil)
                    }
                    if sample == nil {
                        NavigationLink("Compare with published price ranges") {
                            HomeBidAssessmentView(reading: reading)
                        }
                    }
                    NavigationLink("Seeds and goods") { ShopShelvesView(reading: reading) }
                    LabeledContent("Observed", value: reading.observedAt.formatted())
                    if sample != nil {
                        Text("Sample comparison at the time of this reading")
                    } else {
                        TimelineView(.explicit(([Date.now, reading.observedAt] + [reading.endsAt].compactMap { $0 }).sorted())) { context in
                            Text(reading.period(at: context.date, language: .player))
                            ForEach(reading.unavailableBoards ?? [], id: \.self) { board in
                                Text("\(board.displayTitle) was unavailable during this read.")
                            }
                        }
                        Toggle("Allow live price checks", isOn: Binding(get: { automaticGrant != nil }, set: { enabled in
                            // Keep the reviewed permission available to manage in this visit, including after turning it off.
                            if automaticGrant != nil { reviewedForLiveChecks = foregroundMarket.reviewEligibilityRevision }
                            guard !enabled || mayEnableLiveChecks else { return }
                            UserDefaults.standard.set(enabled, forKey: ForegroundMarket.foregroundChoiceKey)
                            automaticGrant = enabled ? UUID().uuidString : nil
                        }))
                        .disabled(automaticGrant == nil && !mayEnableLiveChecks)
                        if automaticGrant == nil && !mayEnableLiveChecks {
                            Text("Open Starmigo and save a reviewed display to allow live checks.").font(.footnote)
                        }
                        Text("Dear Planet checks while the app is active, every 15 minutes or when a saved period ends. Sprout can check on demand. Checks pause while you review Starmigo and reuse your sign-in and saved board choices.")
                            .font(.footnote)
                        if automaticGrant != nil {
                            if foregroundMarket.checking { ProgressView("Checking prices…") }
                            else if let message = foregroundMarket.message { Text(AnswerCardView.playerLine(message)).font(.footnote) }
                        }
                    }
                    if let end = reading.endsAt { LabeledContent("Period ends", value: end.formatted()) }
                    if let board = reading.board {
                        LabeledContent("Crop board", value: String(localized: "\(board.rowsSeen) listings", locale: PlayerLanguage.locale))
                        if let id = board.filterItemID { LabeledContent("Requested item filter", value: id) }
                        LabeledContent("Board observed", value: board.observedAt.formatted())
                        if let end = board.endsAt { LabeledContent("Board ends", value: end.formatted()) }
                        DisclosureGroup("Listed buyer codes") {
                            BuyerListings(board: board)
                        }
                    }
                }
                if sample == nil {
                    ShopPeriodReminderView(reading: reading)
                        .id(reading.observedAt)
                }
                GuideSection("Crop bids") {
                    if reading.bids.isEmpty { Text("No crops were listed at home.") }
                    if !reading.bids.isEmpty || !boardOnly.isEmpty {
                        TextField("Units of one crop (optional)", text: $quantity)
                            .keyboardType(.numberPad)
                            .focused($editingQuantity)
                            .accessibilityIdentifier("home-crop-units")
                        if !quantity.isEmpty && (Int(quantity) ?? 0) <= 0 { Text("Enter a positive whole number.").font(.footnote) }
                    }
                    ForEach(Array(reading.bids.enumerated()), id: \.offset) { _, bid in
                        VStack(alignment: .leading) {
                            let name = gameNames.playerBid(bid)
                            let price = reading.price(for: bid, units: Int(quantity), language: .player)
                            if textSize.isAccessibilitySize {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(name)
                                    Text(price).foregroundStyle(.secondary)
                                }
                                .accessibilityElement(children: .combine)
                            } else {
                                LabeledContent(name, value: price)
                            }
                            comparison(for: bid, in: reading)
                        }
                    }
                }
                if !boardOnly.isEmpty {
                    GuideSection("On the board only") {
                        ForEach(boardOnly, id: \.itemID) { crop in
                            VStack(alignment: .leading) {
                                Text(gameNames.playerBid(crop))
                                comparison(for: crop, in: reading)
                            }
                        }
                    }
                }
            }
            Section {
                Button("Open Starmigo shop") { connecting = true }
                    .disabled(opening)
                Button(reading == nil ? String(localized: "Open shop reading from Files") : String(localized: "Choose another shop reading")) { picking = true }
                    .disabled(opening)
                if let saved = reading {
                    Button("Clear shop history", role: .destructive) { clearingHistory = true }
                        .disabled(opening)
                        .confirmationDialog("Clear home bids and shelves on this device?", isPresented: $clearingHistory) {
                            if saved.hasOtherPrices || saved.hasOtherShelves {
                                Button("Keep only the selected display", role: .destructive) { clear(saved, keepSelected: true) }
                            }
                            Button("Forget all displays and visit codes", role: .destructive) { clear(saved, keepSelected: false) }
                        } message: {
                            Text("Forgetting all displays also cancels the shop reminder. Your price targets and crop counts stay saved.")
                        }
                }
                if reading == nil && sample == nil {
                    NavigationLink("Price watches") {
                        PriceWatchesView(reading: nil, journal: .device, sample: false)
                    }
                    Button("Explore a sample shop") {
                        do {
                            sample = try HomeShopReading.bundledSample()
                        } catch { failure = String(localized: "Couldn’t open the sample shop.") }
                    }
                }
                if opening { ProgressView("Opening reading…") }
                if let failure { Text(failure).foregroundStyle(.secondary) }
                DisclosureGroup("About saved shop readings") {
                    Text("Save a display or import a readings file to keep dated home bids, seeds and goods on this device. Only the selected display keeps buyer and seed visit codes. The shop has no planet ID. Clear history when switching accounts. Check availability before traveling.")
                        .font(.footnote)
                }
            }
        }
        // The sample replaces the empty shop. Start at its heading instead of retaining the opener's scroll position.
        .id(sample != nil)
        .navigationTitle(title)
        .barStays()
        .accessibilityIdentifier("home-crop-bids")
        .toolbar { if sample == nil, let screenshots { screenshots } }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                if editingQuantity {
                    Spacer()
                    Button("Done") { editingQuantity = false }
                }
            }
        }
        .onAppear(perform: receiveReminder)
        .onChange(of: requests.pending) { _ in receiveReminder() }
        .sheet(isPresented: $connecting) {
            StarmigoShopSheet(previous: reading) { display in
                reading = try await journal.save(display)
                reviewedForLiveChecks = foregroundMarket.reviewEligibilityRevision
                sample = nil
                quantity = ""
                failure = nil
            }
        }
        .onChange(of: foregroundMarket.saved) { saved in
            guard acceptsAutomaticDisplay, let saved, saved.observedAt > (reading?.observedAt ?? .distantPast) else { return }
            self.reading = saved
        }
        .task(id: scenePhase) {
            guard scenePhase == .active, sample == nil, !connecting, !opening else { return }
            defer { loadingDisplay = false }
            let previous = reading
            do {
#if targetEnvironment(simulator)
                // Exercise current deadlines without importing a live player's shop into the simulator.
                if let fixture = ProcessInfo.processInfo.environment["JOURNAL_TEST_HOME_SHOP"] {
                    if loadingDisplay {
                        reading = try JSONDecoder().decode(HomeShopReading.self, from: Data(fixture.utf8))
                    }
                    return
                }
#endif
                let saved = try await journal.read()
                guard !Task.isCancelled, sample == nil, !connecting, !opening, reading == previous else { return }
                reading = saved
                failure = nil
            }
            catch {
                guard !Task.isCancelled, sample == nil, !connecting, !opening, reading == previous else { return }
                failure = String(localized: "Couldn’t open the saved display. Choose its source file to recover it.")
            }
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
                        reviewedForLiveChecks = nil
                        sample = nil
                        quantity = ""
                    }
                    catch HomeShopJournal.ImportError.conflictingReadings { failure = String(localized: "Shop displays disagree at the same time. Check your saved dates and the selected file.") }
                    catch { failure = String(localized: "Choose a Petit Planet readings export with a dated home crop display.") }
                }
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError { failure = String(localized: "Couldn’t open the selected file.") }
            }
        }
    }

    private func clear(_ saved: HomeShopReading, keepSelected: Bool) {
        opening = true
        Task {
            defer { opening = false }
            do {
                reading = try await journal.clearHistory(of: saved, keepSelected: keepSelected)
                if !keepSelected {
                    ShopPeriodReminderView.cancelReminder()
                    reviewedForLiveChecks = nil
                    quantity = ""
                }
                failure = nil
            } catch {
                failure = String(localized: "Couldn’t clear history. Reopen home bids and check the selected display.")
            }
        }
    }

    @ViewBuilder
    private func comparison(for bid: HomeShopReading.Bid, in reading: HomeShopReading) -> some View {
        if let board = reading.board {
            TimelineView(.explicit(([Date.now] + reading.priceChanges()).sorted())) { context in
                let asOf = sample == nil ? context.date : max(reading.observedAt, board.observedAt)
                if let advice = reading.boardAdvice(for: bid, units: Int(quantity), at: asOf, language: .player) {
                    MarketAdviceView(advice: advice).font(.subheadline)
                }
            }
        }
    }
}

private struct HomeBidAssessmentView: View {
    @Environment(\.gameNames) private var gameNames
    let reading: HomeShopReading
    @State private var references: [HomeBidReference]?
    @State private var query = ""
    @State private var loadFailed = false
    @State private var attempt = 0

    private var matches: [HomeBidReference] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return (references ?? []).filter {
            term.isEmpty || $0.itemID == term || GameNames.finds(term, in: [$0.name]) || gameNames.matchesMarket($0.itemID, query: term)
        }
    }

    var body: some View {
        GuideRoom {
            Section {
                LabeledContent("Observed", value: reading.observedAt.formatted())
                TimelineView(.explicit(([Date.now, reading.observedAt] + [reading.endsAt].compactMap { $0 }).sorted())) { clock in
                    Text(reading.period(at: clock.date, language: .player))
                }
            }
            if let references {
                Section {
                    if references.isEmpty {
                        Text("No crops were listed in this display.")
                    } else if matches.isEmpty {
                        Text("No matching crop grade in this display.")
                    }
                    ForEach(Array(matches.enumerated()), id: \.offset) { _, reference in
                        referenceRow(reference)
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("The published range describes the catalogue. Check the bid period before selling.")
                        Link("Miracle Parade crop grades", destination: CropTable.source)
                    }
                }
            } else if loadFailed {
                Text("Couldn’t open the crop catalogue. Your saved bids are still available.")
                Button("Try again") { attempt += 1 }
            } else {
                ProgressView("Opening the crop catalogue…")
            }
        }
        .navigationTitle("Published price ranges")
        .searchable(text: $query, prompt: Text("Crop name"))
        .task(id: [String(attempt), gameNames.code]) {
            loadFailed = false
            do {
                let table = try await CropTable.load(language: gameNames.code)
                try Task.checkCancellation()
                references = table.homeBidReferences(for: reading, copy: .player)
            } catch {
                if !Task.isCancelled { loadFailed = true }
            }
        }
    }

    private func referenceRow(_ reference: HomeBidReference) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(gameNames.playerMarket(reference.itemID, fallback: reference.name)).font(.headline)
            Text(reference.bidLabel).font(.title3.weight(.semibold)).monospacedDigit()
            if let range = reference.range {
                if let bid = reference.bid, range.contains(bid), range.lowerBound < range.upperBound {
                    ProgressView(value: Double(bid - range.lowerBound), total: Double(range.upperBound - range.lowerBound))
                        .accessibilityHidden(true)
                }
                LabeledContent("Published range", value: String(localized: "\(range.lowerBound)–\(range.upperBound) Dough", locale: PlayerLanguage.locale))
            }
            if let base = reference.base { LabeledContent("Base price", value: String(localized: "\(base) Dough", locale: PlayerLanguage.locale)) }
            if let detail = reference.comparison { Text(detail).font(.footnote).foregroundStyle(.secondary) }
            if let grade = reference.itemID, reading.watchableCrops.contains(where: { $0.itemID == grade }) {
                NavigationLink("Watch this grade") {
                    PriceWatchesView(reading: reading, journal: .device, sample: false, initialGrade: grade)
                }
            }
        }
        .textSelection(.enabled)
    }
}

private struct HomePriceHistoryView: View {
    @Environment(\.gameNames) private var gameNames
    let reading: HomeShopReading
    let journal: PlayGoalJournal
    let sample: Bool
    @State private var selected = ""

    var body: some View {
        let crops = reading.historicalCrops
        let grade = selected.isEmpty ? crops.first?.itemID ?? "" : selected
        let points = reading.priceHistory(itemID: grade, language: .player)
        GuideRoom {
            if crops.isEmpty {
                Text("None of the saved home bids could be matched to a crop.")
            } else {
                Section {
                    Picker("Crop grade", selection: Binding(get: { grade }, set: { selected = $0 })) {
                        ForEach(crops, id: \.itemID) { crop in
                            if let id = crop.itemID { Text(gameNames.playerBid(crop)).tag(id) }
                        }
                    }
                    .wholeChoiceAtLargeText()
                } footer: {
                    Text(sample ? String(localized: "Made-up home bids.") : String(localized: "These readings belong to this device. Starmigo supplies no planet ID. Changes between visits are unknown."))
                }
                GuideSection("Across saved displays") {
                    Text(CropPricePoint.summary(points, language: .player))
                    if points.last?.id != reading.observedAt {
                        Text("Your selected display is older. Price watches still check that display.").font(.footnote)
                    }
                    if reading.watchableCrops.contains(where: { $0.itemID == grade }) {
                        NavigationLink("Watch this grade") {
                            PriceWatchesView(reading: reading, journal: journal, sample: sample, initialGrade: grade)
                        }
                    }
                }
                GuideSection("Newest first") {
                    ForEach(points.reversed()) { point in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(point.price).font(.headline)
                            if let delta = point.comparison(language: .player) { Text("\(delta) since the preceding display") }
                            Text(point.id.formatted()).foregroundStyle(.secondary)
                            if point.id == reading.observedAt { Text("Selected display").font(.caption) }
                            if let end = point.endsAt { Text("Period end \(end.formatted())").font(.caption) }
                        }
                    }
                    if !reading.hasOtherPrices { Text("Save another display to compare prices.") }
                }
            }
        }
        .navigationTitle("Home price history")
    }
}

struct PriceWatchesView: View {
    @Environment(\.gameNames) private var gameNames
    @Environment(\.scenePhase) private var phase
    @State var reading: HomeShopReading?
    @ObservedObject private var foregroundMarket = ForegroundMarket.shared
    let journal: PlayGoalJournal
    let sample: Bool
    var initialGrade: String?
    @State private var plan: PlayGoals?
    @State private var settings: PriceNoticeSettings?
    private var targets: [PriceWatch] { plan?.watches ?? [] }
    @State private var selected = ""
    @State private var minimum = ""
    @State private var busy = true
    @State private var failure: String?
    @FocusState private var typing: Bool

    var body: some View {
        let crops = reading?.watchableCrops ?? []
        let saved = targets.first { $0.itemID == selected }
        let draft = Int(minimum).flatMap { reading?.priceWatch(itemID: selected, minimum: $0) }
        let preview = draft?.minimum == saved?.minimum ? nil : draft
        GuideRoom {
            Section {
                if let reading, !crops.isEmpty {
                    Picker("Crop grade", selection: $selected) {
                        if !selected.isEmpty, !crops.contains(where: { $0.itemID == selected }) {
                            Text("Previously selected grade · not in current display").tag(selected)
                        }
                        ForEach(crops, id: \.itemID) { bid in
                            if let id = bid.itemID { Text(gameNames.playerBid(bid)).tag(id) }
                        }
                    }
                    .wholeChoiceAtLargeText()
                    TextField("Minimum Dough per unit", text: $minimum).keyboardType(.numberPad).focused($typing)
                    Button(saved == nil ? String(localized: "Watch this price") : String(localized: "Update target")) {
                        guard let draft else { return }
                        change(draft.itemID, draft.minimum)
                    }
                    .disabled(preview == nil)
                    if let draft {
                        Text(CropPricePoint.targetHistory(reading.priceHistory(itemID: selected, language: .player),
                                                          minimum: draft.minimum, language: .player))
                            .font(.subheadline)
                    } else if !minimum.isEmpty { Text("Enter a positive whole number.") }
                } else if reading == nil {
                    Text("Open a shop display to check bids or set a new target.")
                } else {
                    Text("None of the crops in this display could be recognized.")
                }
                if let failure { Text(failure) }
            } footer: {
                Text(sample ? String(localized: "Practice with sample prices at the time of this reading. These targets stay in the sample.") :
                     String(localized: "Targets belong to the device plan. \(PriceNoticeSettings.timing)"))
            }
            if let reading, preview != nil || !targets.isEmpty {
                let boundaries = [Date.now] + reading.priceChanges()
                GuideSection("Selected display") {
                    Text("Shop observed \(reading.observedAt.formatted(.dateTime.locale(PlayerLanguage.locale)))")
                    if let board = reading.board { Text("Board observed \(board.observedAt.formatted(.dateTime.locale(PlayerLanguage.locale)))") }
                    else { Text("Home bids only. No buyer board saved with this display.") }
                    if let end = reading.endsAt { Text("Home period ends \(end.formatted(.dateTime.locale(PlayerLanguage.locale)))") }
                    if let end = reading.board?.endsAt { Text("Board ends \(end.formatted(.dateTime.locale(PlayerLanguage.locale)))") }
                    TimelineView(.explicit(boundaries.sorted())) { context in
                        let time = sample ? max(reading.observedAt, reading.board?.observedAt ?? reading.observedAt) : context.date
                        if let preview {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Preview · not saved").font(.headline)
                                Text(gameNames.playerWatch(preview))
                                MarketAdviceView(advice: preview.evaluate(reading, at: time, language: .player).advice)
                            }
                        }
                        if !targets.isEmpty { Text("Your targets").font(.headline) }
                        ForEach(targets) { watch in targetRow(watch, advice: watch.evaluate(reading, at: time, language: .player).advice) }
                    }
                    Text("Confirm the bid in game before travelling.").font(.footnote)
                }
            } else if reading == nil {
                GuideSection("Your targets") {
                    if targets.isEmpty && !busy && failure == nil { Text("No price watches saved on this device.") }
                    ForEach(targets) { watch in targetRow(watch, advice: nil) }
                }
            }
        }
        .disabled(busy)
        .navigationTitle("Price watches")
        .onChange(of: foregroundMarket.saved) { display in
            guard !sample, let display, display.observedAt > (reading?.observedAt ?? .distantPast) else { return }
            reading = display
            if selected.isEmpty { selected = initialGrade ?? display.watchableCrops.first?.itemID ?? "" }
            Task { await loadTargets() }
        }
        .scrollDismissesKeyboard(.immediately)
        .onChange(of: selected) { id in
            minimum = targets.first { $0.itemID == id }.map { String($0.minimum) } ?? ""
        }
        .task(id: phase) {
            guard phase == .active else { return }
            await loadTargets()
            if selected.isEmpty { selected = initialGrade ?? crops.first?.itemID ?? "" }
            if !sample {
                let current = await PriceWatchAlerts.settings()
                guard !Task.isCancelled else { return }
                settings = current
            }
            busy = false
        }
    }

    private func loadTargets() async {
        do {
            let current = try await journal.read(.personal)
            if !Task.isCancelled { plan = current }
        } catch { failure = String(localized: "Couldn’t open the device plan.") }
    }

    private func targetRow(_ watch: PriceWatch, advice: MarketAdvice?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(gameNames.playerWatch(watch)).font(.headline)
            if let advice { MarketAdviceView(advice: advice) }
            if !sample, let settings, let plan {
                let enabled = plan.notifies(watch)
                Toggle("Notify me when my price is met", isOn: Binding(get: { enabled }, set: {
                    changeNotifications($0, for: watch)
                }))
                .accessibilityLabel("Notify me when my price is met for \(gameNames.playerMarket(watch.itemID, fallback: watch.name))")
                .accessibilityIdentifier("Notify me when my price is met")
                let boundaries = [Date.now, plan.notifiedPeriod(for: watch)].compactMap { $0 }
                TimelineView(.explicit(boundaries.sorted())) { context in
                    Text(settings.message(for: watch, in: plan, at: context.date, language: .player))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if enabled && !settings.allowed, let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                    Link("Open notification settings", destination: url)
                }
            }
            Button("Stop watching \(gameNames.playerMarket(watch.itemID, fallback: watch.name))") { change(watch.itemID, nil) }
                .buttonStyle(.borderless)
        }
    }

    private func changeNotifications(_ enabled: Bool, for watch: PriceWatch) {
        typing = false
        busy = true
        failure = nil
        Task {
            defer { busy = false }
            do {
                if enabled { settings = try await PriceWatchAlerts.allowNotifications() }
                plan = try await journal.setWatchNotifications(enabled, for: watch)
            } catch {
                failure = String(localized: "Couldn’t change notifications. Check this watch and try again.")
            }
        }
    }

    private func change(_ id: String, _ amount: Int?) {
        typing = false
        busy = true
        failure = nil
        Task {
            defer { busy = false }
            do {
                plan = try await journal.setWatch(itemID: id, minimum: amount, display: reading)
                if selected == id { minimum = amount.map(String.init) ?? "" }
            } catch { failure = String(localized: "Couldn’t change this target. Check the grade and try again.") }
        }
    }
}

/// Each sale input owns its keyboard focus, even when the form spans two columns.
enum HarvestField: Hashable {
    case crop(String)
    case extraCrop(UUID)
    case extraQuantity(UUID)
    case target
}

/// Both sale screens use the same target and a blank field means the full available harvest.
struct HarvestTarget: View {
    @Binding var target: String
    let editing: FocusState<HarvestField?>.Binding

    var body: some View {
        Section {
            TextField("Dough to raise (optional)", text: $target).keyboardType(.numberPad).focused(editing, equals: .target)
        } footer: {
            Text("Leave blank to compare every available stack. A target uses the fewest units at confirmed bids, preferring home on a tie.")
        }
    }
}

private struct HarvestView: View {
    @Environment(\.gameNames) private var gameNames
    @State var reading: HomeShopReading
    let sample: Bool
    let goals: PlayGoalJournal
    let updated: (HomeShopReading) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var amounts: [String: String] = [:]
    @State private var others: [ExtraCrop] = []
    @State private var travel = SaleTravel()
    @State private var target = ""
    @State private var readingShop = false
    @ObservedObject private var foregroundMarket = ForegroundMarket.shared
    @State private var retainedCrops: [HomeShopReading.Bid] = []
    private var validTarget: Bool { target.isEmpty || (Int(target) ?? 0) > 0 }
    @FocusState private var editing: HarvestField?

    private struct ExtraCrop: Identifiable {
        let id = UUID()
        var crop = ""
        var amount = ""
    }

    private var choices: [HomeShopReading.Bid] {
        var seen = Set<String>()
        return (reading.bids + reading.boardOnlyCrops + retainedCrops).filter { bid in
            guard let key = bid.itemID ?? bid.name, !key.isEmpty else { return false }
            return seen.insert(key).inserted
        }
    }

    private var entries: [HarvestStack] {
        choices.compactMap { bid -> HarvestStack? in
            let key = bid.itemID ?? bid.label
            guard let text = amounts[key], !text.isEmpty else { return nil }
            return HarvestStack(crop: key, quantity: Int(text) ?? 0)
        } + others.filter { !$0.crop.isEmpty || !$0.amount.isEmpty }.map {
            HarvestStack(crop: $0.crop, quantity: Int($0.amount) ?? 0)
        }
    }

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 720 && !typeSize.isAccessibilitySize
            let harvest = entries
            TimelineView(.explicit(([Date.now] + reading.priceChanges()).sorted())) { context in
                let at = sample ? max(reading.observedAt, reading.board?.observedAt ?? reading.observedAt) : context.date
                let advice = validTarget && !harvest.isEmpty
                    ? reading.harvestAdvice(harvest, at: at, targetDough: Int(target), travel: travel, names: gameNames, language: .player) : nil
                if wide {
                    HStack(alignment: .top, spacing: 28) {
                        ScrollView { quantities.padding(.vertical, 18) }
                            .frame(maxWidth: 435)
                        ScrollView { comparison(advice, entries: harvest).padding(.vertical, 18) }
                    }
                } else {
                    compact(advice, entries: harvest)
                }
            }
            .padding(.horizontal, wide ? 28 : 18)
            .frame(maxWidth: 1250)
            .frame(maxWidth: .infinity)
            .scrollDismissesKeyboard(.interactively)
        }
        .background { OrbitPalette.sky.ignoresSafeArea() }
        .environment(\.colorScheme, .dark)
        .tint(HarvestSlipPalette.honey)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .navigationTitle("Compare my harvest")
        .barStays()
        .sheet(isPresented: $readingShop) {
            StarmigoShopSheet(previous: reading) { display in
                let saved = try await HomeShopJournal.appDisplay.save(display)
                acceptDisplay(saved)
            }
        }
        .onChange(of: foregroundMarket.saved) { display in
            guard !sample, !readingShop, let display, display.observedAt > reading.observedAt else { return }
            acceptDisplay(display)
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Done") { editing = nil } }
        }
    }

    private func compact(_ advice: MarketAdvice?, entries: [HarvestStack]) -> some View {
        ScrollViewReader { page in
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    quantities
                    comparison(advice, entries: entries)
                        .id("harvest-comparison")
                }
                .padding(.vertical, 18)
            }
            .safeAreaInset(edge: .bottom, spacing: 8) {
                if editing == nil, let total = advice?.harvest?.total {
                    Button {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24)) {
                            page.scrollTo("harvest-comparison", anchor: .top)
                        }
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("See sale estimate").font(.caption.weight(.semibold))
                                Text(total).font(.headline).monospacedDigit()
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "arrow.down").accessibilityHidden(true)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .frame(minHeight: 44)
                        .background(HarvestSlipPalette.honey, in: RoundedRectangle(cornerRadius: 16))
                        .foregroundStyle(HarvestSlipPalette.ink)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("harvest-result-jump")
                    .accessibilityLabel("See sale estimate")
                    .accessibilityValue(total)
                }
            }
        }
    }

    private func acceptDisplay(_ display: HomeShopReading) {
        retainedCrops = choices.filter { !(amounts[$0.itemID ?? $0.label] ?? "").isEmpty }
        reading = display
        updated(display)
    }

    private var quantities: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(sample ? String(localized: "Sample harvest") : String(localized: "My harvest"))
                .font(.system(.title2, design: .rounded, weight: .bold))
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(choices.enumerated()), id: \.offset) { _, bid in
                    let key = bid.itemID ?? bid.label
                    let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                        : AnyLayout(HStackLayout(spacing: 12))
                    layout {
                        Text(gameNames.playerBid(bid)).font(.body.weight(.semibold))
                        if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
                        TextField("Units", text: Binding(get: { amounts[key] ?? "" }, set: { amounts[key] = $0 }),
                                  prompt: Text("Units").foregroundColor(.white.opacity(0.78)))
                            .keyboardType(.numberPad).multilineTextAlignment(.trailing)
                            .monospacedDigit().padding(10)
                            .frame(minWidth: 78, maxWidth: typeSize.isAccessibilitySize ? .infinity : 110, minHeight: 44)
                            .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                            .accessibilityLabel("Units of \(gameNames.playerBid(bid))").focused($editing, equals: .crop(key))
                    }
                    .padding(.vertical, 9)
                    Divider()
                }
                ForEach($others) { $other in
                    let id = other.id
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("Crop name", text: $other.crop)
                            .focused($editing, equals: .extraCrop(id))
                        TextField("Units to sell", text: $other.amount).keyboardType(.numberPad)
                            .focused($editing, equals: .extraQuantity(id))
                        Button("Remove crop", role: .destructive) { others.removeAll { $0.id == id } }
                            .font(.subheadline)
                    }
                    .textFieldStyle(.roundedBorder)
                    .padding(.vertical, 12)
                    Divider()
                }
                Button("Add another crop") { others.append(ExtraCrop()) }
                    .font(.body.weight(.semibold)).padding(.vertical, 12)
            }
            .padding(.horizontal, 16)
            .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 24))
            Text("Enter the quantities available to sell. Leave other crops blank.")
                .font(.footnote).foregroundStyle(.secondary)
            TextField("Dough to raise (optional)", text: $target,
                      prompt: Text("Dough to raise (optional)").foregroundColor(.white.opacity(0.78)))
                .keyboardType(.numberPad).focused($editing, equals: .target)
                .padding(14).background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 18))
            Text("Leave blank to compare every available stack. A target uses the fewest units at confirmed bids, preferring home on a tie.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .foregroundStyle(.white)
    }

    private func comparison(_ advice: MarketAdvice?, entries: [HarvestStack]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Where to sell").font(.system(.title2, design: .rounded, weight: .bold)).foregroundStyle(.white)
            VStack(alignment: .leading, spacing: 14) {
                if !sample {
                    Button("Read current Starmigo prices") {
                        editing = nil
                        readingShop = true
                    }
                    LabeledContent("Observed", value: reading.observedAt.formatted())
                }
                if !validTarget { Text("Enter a positive whole Dough target.") }
                else if entries.isEmpty { Text("Enter a quantity to compare home with one buyer visit.") }
                else if let advice {
                    if advice.harvest != nil { Text("Worked out, not kept").font(.caption.weight(.semibold)) }
                    MarketAdviceView(advice: advice, travel: $travel, receipt: true)
                    if sample { Text("Made-up prices at the time of the sample reading.").font(.footnote) }
                    if entries.count <= 100 && entries.allSatisfy({ $0.quantity > 0 && !$0.crop.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                        NavigationLink("Ask about this harvest") {
                            PlanetChat(scope: .personal, cards: [], goals: goals, sample: sample, harvest: entries,
                                       targetDough: Int(target), travel: travel)
                        }
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(HarvestSlipPalette.paper, in: RoundedRectangle(cornerRadius: 24))
            .foregroundStyle(HarvestSlipPalette.ink)
            .environment(\.colorScheme, .light)
            .tint(HarvestSlipPalette.ink)
        }
    }
}

extension View {
    /// A picker's menu shortens a long choice at the largest text sizes. Its own page shows the choice whole.
    func wholeChoiceAtLargeText() -> some View { modifier(WholeChoiceAtLargeText()) }
}

private struct WholeChoiceAtLargeText: ViewModifier {
    @Environment(\.dynamicTypeSize) private var textSize

    func body(content: Content) -> some View {
        if textSize.isAccessibilitySize { content.pickerStyle(.navigationLink) } else { content }
    }
}
