import PlanetCore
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
                                Text("\(crop.itemID) · counted \(crop.observedAt.formatted())").font(.caption).foregroundStyle(.secondary)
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
            do { plan = try await journal.read(scope) }
            catch { self.error = "Couldn’t open this planet’s crop counts."; return }
            do { shop = sample ? try HomeShopReading.bundledSample() : try await HomeShopJournal.device.read() }
            catch { self.error = "Couldn’t read the home shop. You can still record a crop by item ID." }
        }
        .sheet(item: $editor) { draft in
            CropEditor(draft: draft, shop: shop) { value, forget in
                if forget { plan = try await journal.forgetCrop(itemID: value.itemID, in: scope) }
                else {
                    guard let count = Int(value.units) else { throw PlayGoalJournal.InputError.invalidBagCount }
                    plan = try await journal.recordCrop(itemID: value.itemID, name: value.name, quantity: count, in: scope)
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
    let save: (CropDraft, Bool) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var saving = false
    @State private var failed = false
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
                TextField("Units counted", text: $draft.units).keyboardType(.numberPad)
                if let existing = draft.existing {
                    Text("Last counted \(existing.observedAt.formatted())").font(.footnote)
                    Button("Forget this count", role: .destructive) { forgetting = true }
                }
                if failed { Text("Couldn’t save the change. Your previous count is still available.") }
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
            catch { failed = true }
        }
    }
}

private struct BagSaleView: View {
    let plan: PlayGoals
    let shop: HomeShopReading?
    let sample: Bool
    @State private var reserves: [String: String] = [:]
    @FocusState private var editing: Bool

    var body: some View {
        List {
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
                    Text(plan.bagSale(using: shop, keep: keep, at: at)).textSelection(.enabled)
                }
            }
        }
        .navigationTitle("Bag surplus")
        .toolbar { ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Done") { editing = false } } }
    }
}
