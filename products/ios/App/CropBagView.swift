import PlanetCore
import PhotosUI
import SwiftUI

struct CropBagView: View {
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    @State private var plan: PlayGoals?
    @State private var shop: HomeShopReading?
    @State private var editor: CropDraft?
    @State private var error: String?

    var body: some View {
        List {
            if let plan {
                Section {
                    Button("Record a crop count") { editor = CropDraft() }
                    ForEach(plan.cropBag) { crop in
                        Button {
                            editor = CropDraft(existing: crop)
                        } label: {
                            VStack(alignment: .leading) {
                                LabeledContent(crop.label, value: "\(crop.quantity) units")
                                if plan.needsRecount(crop) {
                                    Text("Counted before a recipe or gift was finished. Tap to check the quantity.").font(.footnote)
                                }
                                Text("\(crop.itemID) · \(crop.sourceLabel) · \(crop.observedAt.formatted())").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: { Text("Counts you reported") } footer: {
                    if let role = scope.role { Text("Planet \(role.uid) · \(role.server)") }
                }
                if !plan.cropBag.isEmpty {
                    NavigationLink("Compare bag at home shop") { BagSaleView(plan: plan, shop: shop, sample: sample) }
                }
            } else if error == nil { ProgressView("Opening crop bag…") }
            if let error { Text(error) }
        }
        .navigationTitle("Crop bag")
        .task {
            let savedPlan: PlayGoals
            do { savedPlan = try await journal.read(scope) }
            catch { self.error = "Couldn’t open this planet’s crop counts."; return }
            do { shop = try await HomeShopReading.forJournal(sample: sample) }
            catch { self.error = "Couldn’t read the home shop. You can still record a crop by item ID." }
            // The editor takes the shop visible when its sheet opens.
            plan = savedPlan
        }
        .sheet(item: $editor) { [shop] draft in
            CropEditor(draft: draft, shop: shop, sample: sample) { value, forget in
                if forget { plan = try await journal.forgetCrop(itemID: value.itemID, in: scope) }
                else {
                    guard let count = Int(value.units) else { throw PlayGoalJournal.InputError.invalidBagCount }
                    plan = try await journal.recordCrop(itemID: value.itemID, name: value.name, quantity: count,
                                                        in: scope, screenshotTakenAt: value.screenshotTakenAt)
                }
            }
        }
    }
}

private struct CropDraft: Identifiable {
    let id = UUID()
    let existing: BagCrop?
    var itemID: String
    var name: String
    var units: String
    var screenshotTakenAt: Date?
    init(existing: BagCrop? = nil) {
        self.existing = existing
        itemID = existing?.itemID ?? ""
        name = existing?.name ?? ""
        units = existing.map { String($0.quantity) } ?? ""
    }
}

private struct CropEditor: View {
    @State var draft: CropDraft
    let shop: HomeShopReading?
    let sample: Bool
    let save: (CropDraft, Bool) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var saving = false
    @State private var error: String?
    @State private var forgetting = false
    @State private var choosingShopGrade = false

    private var shopGrades: [HomeShopReading.Bid] {
        guard let shop else { return [] }
        return (shop.bids + shop.boardOnlyCrops).filter { $0.itemID?.isEmpty == false }
    }

    var body: some View {
        NavigationStack {
            Form {
                if draft.existing == nil {
                    NavigationLink("Find a crop by name") {
                        CropGradePicker { grade in
                            draft.itemID = grade.itemID
                            draft.name = grade.name
                        }
                    }
                }
                if draft.existing == nil, !shopGrades.isEmpty {
                    Button("Choose from shop") { choosingShopGrade = true }
                }
                TextField("Market item ID", text: $draft.itemID).disabled(draft.existing != nil)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("Crop name (optional)", text: $draft.name)
                BagCountFields(sample: sample, units: $draft.units, screenshotTakenAt: $draft.screenshotTakenAt, error: $error)
                if let existing = draft.existing {
                    Text("Last counted \(existing.observedAt.formatted())").font(.footnote)
                    Button("Forget this count", role: .destructive) { forgetting = true }
                }
                if let error { Text(error) }
            }
            .disabled(saving)
            .navigationDestination(isPresented: $choosingShopGrade) {
                List(Array(shopGrades.enumerated()), id: \.offset) { _, bid in
                    Button("\(bid.label) [\(bid.itemID ?? "")]") {
                        draft.itemID = bid.itemID ?? ""
                        draft.name = bid.name ?? ""
                        choosingShopGrade = false
                    }
                    .accessibilityIdentifier("shop-grade-\(bid.itemID ?? "")")
                }
                .navigationTitle("Shop grades")
            }
            .navigationTitle("Record crop")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { commit(false) }.disabled(saving || draft.itemID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (Int(draft.units) ?? -1) < 0)
                }
            }
            .confirmationDialog("Forget this crop count?", isPresented: $forgetting) {
                Button("Forget count", role: .destructive) { commit(true) }
            }
        }
    }

    private func commit(_ forget: Bool) {
        saving = true
        Task {
            defer { saving = false }
            do { try await save(draft, forget); dismiss() }
            catch PlayGoalJournal.InputError.supersededCount {
                error = "This crop already has a count from that time or later. Check the screenshot time or record a current count."
            } catch { self.error = "Couldn’t save the change. Your previous count is still available." }
        }
    }
}

/// The editor retains only the proposed quantity and time until the player saves.
struct BagCountFields: View {
    let sample: Bool
    @Binding var units: String
    @Binding var screenshotTakenAt: Date?
    @Binding var error: String?

    var body: some View {
        TextField("Units counted", text: $units).keyboardType(.numberPad)
        NavigationLink("Read a bag screenshot") {
            ScreenshotReview(sample: sample, target: .count { quantity, takenAt in
                units = String(quantity)
                screenshotTakenAt = takenAt
                error = nil
            })
        }
        if let takenAt = screenshotTakenAt {
            Text("From your screenshot taken \(takenAt.formatted())").font(.footnote)
            Button("Use a current manual count") { screenshotTakenAt = nil; units = ""; error = nil }
        }
    }
}

/// Keep the photo and recognized text here. Only the selected value leaves this screen.
struct ScreenshotReview: View {
    enum Target {
        case count((Int, Date) -> Void)
        case name(Binding<String>)

        var title: String {
            switch self {
            case .count: "Bag screenshot"
            case .name: "Collection screenshot"
            }
        }
    }

    let sample: Bool
    let target: Target
    @Environment(\.dismiss) private var dismiss
    private enum Input: Equatable { case photo(PhotosPickerItem), sample }
    @State private var input: Input?
    @State private var preview: UIImage?
    @State private var text: ScreenshotText?
    @State private var reading = false
    @State private var units = ""
    @State private var takenAt = Date.now
    @State private var error: String?

    var body: some View {
        Form {
            PhotosPicker(selection: Binding<PhotosPickerItem?>(get: {
                if case .photo(let item) = input { return item }
                return nil
            }, set: { item in if let item { input = .photo(item) } }), matching: .images) {
                Text(preview == nil ? "Choose a " + target.title.lowercased() : "Choose another screenshot")
            }
            if sample, preview == nil, !reading {
                Button("Try the sample bag screenshot") { input = .sample }
            }
            if reading { ProgressView("Reading text on this device…") }
            if let error { Text(error) }
            if let preview, !reading {
                Image(uiImage: preview).resizable().scaledToFit().accessibilityLabel("Your selected screenshot")
                switch target {
                case .name(let name):
                    let names = text?.names ?? []
                    Section {
                        ForEach(names, id: \.self) { title in
                            Button(title) {
                                name.wrappedValue = title
                                dismiss()
                            }
                        }
                    } header: { Text("Select a line for the entry name") } footer: {
                        Text("Check the name, category and status on the next screen. Only the entry you save goes into your notes.")
                    }
                case .count(let choose):
                    countFields(text?.counts ?? [], choose: choose)
                }
            }
        }
        .navigationTitle(target.title)
        .task(id: input) { if let input { await read(input) } }
    }

    @ViewBuilder private func countFields(_ candidates: [ScreenshotCount], choose: @escaping (Int, Date) -> Void) -> some View {
        if !candidates.isEmpty {
            Section("Select the count beside your item") {
                ForEach(Array(candidates.enumerated()), id: \.offset) { _, candidate in
                    Button(candidate.line) { units = String(candidate.quantity) }
                        .accessibilityIdentifier("screenshot-quantity-\(candidate.quantity)")
                }
            }
        }
        Section {
            TextField("Units visible in screenshot", text: $units).keyboardType(.numberPad)
            DatePicker("Screenshot taken", selection: $takenAt, in: ...Date.now)
            Button("Use this count") {
                guard let quantity = Int(units), quantity >= 0 else { return }
                choose(quantity, takenAt)
                dismiss()
            }.disabled((Int(units) ?? -1) < 0)
        } header: { Text("Check the quantity and capture time") } footer: {
            Text("Save the item on the next screen. Only the confirmed count and time enter your bag.")
        }
    }

    @MainActor private func read(_ input: Input) async {
        preview = nil
        units = ""
        text = nil
        error = nil
        reading = true
        defer { if !Task.isCancelled { reading = false } }
        do {
            let bytes: Data?
            switch input {
            case .photo(let item): bytes = try await item.loadTransferable(type: Data.self)
            case .sample:
                bytes = try Bundle.main.url(forResource: "sample-crop-bag", withExtension: "png").map { try Data(contentsOf: $0) }
            }
            guard let data = bytes, let image = UIImage(data: data) else { throw CocoaError(.fileReadCorruptFile) }
            try Task.checkCancellation()
            preview = image
            let result = try await ScreenshotText.read(data)
            try Task.checkCancellation()
            text = result
            switch target {
            case .name where result.names.isEmpty: error = "No readable names found. Try a closer screenshot or type the name in your entry."
            case .count where result.counts.isEmpty: error = "No clear stack count found. You can enter a number you can read in the image."
            default: break
            }
        } catch {
            guard !Task.isCancelled else { return }
            self.error = preview == nil ? "Couldn’t open this image. Choose a screenshot available on this device."
                : "Couldn’t recognize the text. You can still enter what you see manually."
        }
    }
}

struct BagSaleView: View {
    let plan: PlayGoals
    let shop: HomeShopReading?
    let sample: Bool
    var availableMinutes: Int?
    var skipped: Set<UUID> = []
    @State private var reserves: [String: String] = [:]
    @State private var reserveVisit = true
    @FocusState private var editing: Bool

    var body: some View {
        let visit = plan.agenda(availableMinutes: availableMinutes, skipping: skipped)
        List {
            if let minutes = availableMinutes ?? plan.minutes {
                LabeledContent("Visit budget", value: "\(minutes) min")
            }
            ForEach(visit.skipped.filter { !$0.packingItems.isEmpty }) { goal in
                Text("Skipped this visit · \(goal.title)").font(.footnote)
            }
            if !visit.recipeOrders.isEmpty || !visit.giftGoals.isEmpty {
                Section {
                    Toggle("Pack for this visit", isOn: $reserveVisit)
                } footer: {
                    Text("Set aside one craft or gift for each recipe or gift in Next up. Units to keep are minimum totals, including anything packed.")
                }
            }
            Section {
                ForEach(plan.cropBag) { crop in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(crop.label)
                            Text("\(crop.itemID) · \(crop.quantity) counted").font(.caption)
                        }
                        TextField("0", text: Binding(get: { reserves[crop.itemID] ?? "" }, set: { reserves[crop.itemID] = $0 }))
                            .multilineTextAlignment(.trailing).keyboardType(.numberPad).focused($editing)
                            .accessibilityLabel("Keep \(crop.label)")
                    }
                }
            } header: { Text("Units to keep") } footer: {
                Text("Use this device’s home shop prices for the selected bag. Starmigo supplies no planet ID for the shop.")
            }
            Section(sample ? "Sample sale at the reading time" : "Sale estimate") {
                let keep = reserves.filter { !$0.value.isEmpty }.mapValues { Int($0) ?? -1 }
                let dates = [Date.now] + [shop?.observedAt, shop?.board?.observedAt, shop?.endsAt].compactMap { $0 }
                TimelineView(.explicit(dates.sorted())) { context in
                    let at = sample ? (shop?.board?.observedAt ?? shop?.observedAt ?? context.date) : context.date
                    MarketAdviceView(advice: plan.bagSaleAdvice(using: shop, keep: keep, reserveVisit: reserveVisit,
                                                                availableMinutes: availableMinutes, skipping: skipped, at: at))
                }
            }
        }
        .navigationTitle("Bag surplus")
        .toolbar { ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Done") { editing = false } } }
    }
}
