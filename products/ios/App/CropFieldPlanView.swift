import PlanetCore
import PlanetTools
import PhotosUI
import SwiftUI
import UIKit

/// Check a Crown bed for this visit and keep confirmed observations with the selected planet.
struct CropFieldPlanView: View {
    private typealias Position = CropFieldReport.Position
    private typealias Tile = CropFieldReport.Tile
    private typealias Target = CropBreedingAdvice.Target

    @Environment(\.gameNames) private var gameNames

    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    let sampleGuide: FarmingGuide?
    @State private var draft: FieldDraft
    @State private var selection: PhotosPickerItem?
    @State private var reference: FieldPicture?
    @State private var viewingPicture = false
    @State private var pictureError: String?
    @State private var editing: TileDraft?
    @State private var request: UUID?
    @State private var result: FieldResult?
    @State private var failure: String?
    @State private var storedFields: [CropFieldReport.Saved] = []
    @State private var opened: CropFieldReport.Saved?
    @State private var pendingForget: CropFieldReport.Saved?
    @State private var bedName = ""
    @State private var recordedTime: Date?
    @State private var saving = false
    @State private var fieldMessage: String?
    @FocusState private var typing: Bool

    init(crop: String, grade: FarmingGuide.Grade, skill: Int?, watered: Bool?, pests: Bool?,
         journal: PlayGoalJournal, scope: PlayGoalScope, sample: Bool, sampleGuide: FarmingGuide?) {
        self.journal = journal
        self.scope = scope
        self.sample = sample
        self.sampleGuide = sampleGuide
        _draft = State(initialValue: FieldDraft(crop: crop, target: grade == .radiantCrown ? .radiantCrown : .dreamcrown,
                                                skill: skill.map(String.init) ?? "", watered: watered, pests: pests))
    }

    var body: some View {
        GuidePage(.growing, title: "Plan a Crown bed") {
            GuideSection("Crop and target") {
                TextField("Base crop name in English", text: $draft.crop).focused($typing)
                Picker("Crown grade", selection: $draft.target) {
                    ForEach(Target.allCases, id: \.self) { Text($0.title(.player)).tag($0) }
                }
                if sample { Button("Try the sample bed", action: loadSample) }
            }
            if canSave { savedBeds }
            GuideSection("Field layout") {
                Text("Add rows and columns to match your field. Tap a tile to enter what you can confirm.")
                    .font(.footnote)
                grid
                HStack {
                    Button("Add row") { if let last = draft.rows.last, last < Int.max - 1 { draft.rows.append(last + 1) } }
                    Spacer()
                    Button("Add column") { if let last = draft.columns.last, last < Int.max - 1 { draft.columns.append(last + 1) } }
                }
                .buttonStyle(.borderless)
                if !sample {
                    PhotosPicker(selection: $selection, matching: .images) {
                        Text(reference == nil ? String(localized: "Choose a field screenshot") : String(localized: "Choose another screenshot"))
                    }
                    if openingPicture { ProgressView("Opening field screenshot…") }
                    if reference != nil {
                        Button("Open field screenshot") { viewingPicture = true }
                        Button("Remove screenshot") {
                            selection = nil
                            reference = nil
                            pictureError = nil
                            resetResult()
                        }
                    }
                    if let pictureError { Text(pictureError).foregroundStyle(.secondary) }
                    Text("The screenshot stays on this device. Use it as a reference while you enter the tiles.")
                        .font(.footnote)
                }
            }
            Section {
                DisclosureGroup("Seeds, plant stock and crop care") {
                    count(String(localized: "Seeds left"), value: $draft.seeds)
                    count(String(localized: "Plump whole plants already dug up"), value: $draft.dugPlump)
                    count(String(localized: "Strange whole plants already dug up"), value: $draft.dugStrange)
                    count(String(localized: "Plump harvested produce"), value: $draft.pickedPlump)
                    count(String(localized: "Strange harvested produce"), value: $draft.pickedStrange)
                    count(String(localized: "Farming Skill"), value: $draft.skill)
                    condition(String(localized: "Watered this stage?"), value: $draft.watered)
                    condition(String(localized: "Pests present?"), value: $draft.pests)
                }
                Button("Check breeding layout") {
                    typing = false
                    result = nil
                    failure = nil
                    request = UUID()
                }
                .disabled(openingPicture)
                if request != nil, result == nil, failure == nil { ProgressView("Checking the field…") }
                if let failure { Text(failure) }
            }
            if let result {
                GuideSection("What to do in the field") {
                    ForEach(result.lines.indices, id: \.self) { index in
                        let line = result.lines[index]
                        if let url = URL(string: line), url.scheme == "https" {
                            Link(url.host ?? String(localized: "Farming reference"), destination: url)
                        } else {
                            Text(line).textSelection(.enabled)
                        }
                    }
                }
            }
            if canSave { saveBed }
        }
        .scrollDismissesKeyboard(.immediately)
        .onChange(of: draft) { _ in resetResult() }
        .onChange(of: recordedTime) { _ in resetResult() }
        .task(id: request) {
            guard let request else { return }
            await check(request, draft: draft, fieldSource: observation(correction: opened != nil))
        }
        .task(id: selection) { await openPicture(selection) }
        .task(id: scope) { if canSave { await readSavedFields() } }
        .confirmationDialog("Forget this field report?", isPresented: Binding(
            get: { pendingForget != nil }, set: { if !$0 { pendingForget = nil } }
        ), presenting: pendingForget) { report in
            Button("Forget \(report.name)", role: .destructive) { Task { await forget(report) } }
        }
        .sheet(item: $editing) { tile in
            FieldTileEditor(draft: tile, targetCrop: draft.crop, save: { updated in
                draft.tiles[updated.position] = updated
                editing = nil
            }, cancel: { editing = nil })
        }
        .sheet(isPresented: $viewingPicture) {
            if let reference { ScreenshotDetail(image: reference.image) { viewingPicture = false } }
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Done") { typing = false } }
        }
    }

    private var canSave: Bool { !sample && scope.role != nil }
    private var openingPicture: Bool { selection != nil && selection != reference?.item }

    private var savedBeds: some View {
        GuideSection("Saved Crown beds") {
            if let opened {
                Text("\(opened.name) · \(opened.playerProvenance)").font(.subheadline)
                Text("This is an earlier observation. Check which plants, seeds and conditions still apply before acting.")
                    .font(.footnote).foregroundStyle(.secondary)
                Button("Start another bed") { startAnotherBed(after: opened) }
            }
            ForEach(storedFields.reversed()) { report in
                Button {
                    open(report)
                } label: {
                    VStack(alignment: .leading) {
                        Text(report.name)
                        Text(report.playerProvenance).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .swipeActions(allowsFullSwipe: false) {
                    Button("Forget", role: .destructive) { pendingForget = report }
                }
            }
            if storedFields.isEmpty { Text("Save a confirmed layout to find it here later.").foregroundStyle(.secondary) }
        }
        .disabled(saving)
    }

    private var saveBed: some View {
        GuideSection("Save field observation") {
            TextField("Bed name", text: $bedName).focused($typing)
            Toggle("Enter a known observation time", isOn: Binding(
                get: { recordedTime != nil }, set: { recordedTime = $0 ? .now : nil }
            ))
            if recordedTime != nil {
                DatePicker("Observed at", selection: Binding(
                    get: { recordedTime ?? .now }, set: { recordedTime = $0 }
                ), in: ...Date.now)
            }
            if let opened, reference == nil {
                Button("Correct \(opened.name)") { Task { await save(replacing: opened) } }
            }
            Button(opened == nil ? String(localized: "Save this field") : String(localized: "Save as a new observation")) { Task { await save(replacing: nil) } }
            if saving { ProgressView() }
            if let fieldMessage { Text(fieldMessage).font(.footnote) }
        }
        .disabled(saving || openingPicture)
    }

    private func readSavedFields(message: String? = nil) async {
        do {
            storedFields = try await journal.read(scope).cropFields
            fieldMessage = message
        } catch {
            fieldMessage = PlayerError.message(error, fallback: "Couldn’t complete this change to the bed. Reopen the bed and check the current entry.")
        }
    }

    private func open(_ report: CropFieldReport.Saved) {
        selection = nil
        reference = nil
        pictureError = nil
        recordedTime = nil
        opened = report
        bedName = report.name
        draft = FieldDraft(saved: report)
        fieldMessage = nil
        resetResult()
    }

    private func startAnotherBed(after report: CropFieldReport.Saved) {
        opened = nil
        bedName = ""
        recordedTime = nil
        selection = nil
        reference = nil
        pictureError = nil
        fieldMessage = nil
        draft = FieldDraft(crop: report.crop, target: report.target, skill: "", watered: nil, pests: nil)
        resetResult()
    }

    private func observation(correction: Bool) -> (source: CropFieldReport.Source, time: String?) {
        let prior = correction ? opened?.field : nil
        let source = reference != nil ? .screenshot : prior?.source ?? .playerReport
        let stamp = recordedTime?.ISO8601Format() ?? (reference == nil ? prior?.observedAt : reference?.takenAt?.ISO8601Format())
        return (source, stamp)
    }

    private func save(replacing previous: CropFieldReport.Saved?) async {
        guard !saving else { return }
        typing = false
        saving = true
        defer { saving = false }
        do {
            let evidence = observation(correction: previous != nil)
            let report = CropFieldReport.Saved(id: previous?.id ?? UUID(), name: bedName, crop: draft.crop,
                target: draft.target, field: try draft.report(source: evidence.source, observedAt: evidence.time))
            try await journal.saveCropField(report, replacing: previous, in: scope)
            open(report)
            await readSavedFields(message: "Saved \(report.name).")
        } catch {
            fieldMessage = PlayerError.message(error, fallback: "Couldn’t complete this change to the bed. Reopen the bed and check the current entry.")
        }
    }

    private func forget(_ report: CropFieldReport.Saved) async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        do {
            let removed = try await journal.forgetCropField(report, in: scope)
            if opened?.id == report.id { startAnotherBed(after: report) }
            await readSavedFields(message: removed ? String(localized: "Forgot \(report.name).", locale: PlayerLanguage.locale) : String(localized: "That report was already removed."))
        } catch {
            fieldMessage = PlayerError.message(error, fallback: "Couldn’t complete this change to the bed. Reopen the bed and check the current entry.")
        }
    }

    private var grid: some View {
        ScrollView(.horizontal) {
            Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow {
                    Color.clear.frame(width: 26, height: 1).accessibilityHidden(true)
                    ForEach(draft.columns, id: \.self) { Text("\($0)").font(.caption).accessibilityHidden(true) }
                }
                ForEach(draft.rows, id: \.self) { row in
                    GridRow {
                        Text("\(row)").font(.caption).accessibilityHidden(true)
                        ForEach(draft.columns, id: \.self) { column in
                            tileButton(at: Position(row: row, column: column))
                        }
                    }
                }
            }
        }
    }

    private func tileButton(at position: Position) -> some View {
        let tile = draft.tile(at: position)
        let actions = result?.actions[position] ?? []
        let caption = [tile.state.fieldLabel, tile.crop, tile.grade?.title(.player)].compactMap { $0 }
        return Button {
            typing = false
            editing = TileDraft(tile)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(tile.state.fieldLabel).font(.subheadline)
                if let crop = tile.crop { Text(crop).font(.caption) }
                if let grade = tile.grade { Text(grade.title(.player)).font(.caption) }
                ForEach(actions, id: \.self) { action in
                    Text(action).font(.caption.weight(.semibold))
                }
            }
            .padding(8)
            .frame(width: 116, alignment: .leading)
            .frame(minHeight: 52, alignment: .topLeading)
            .background(Color.accentColor.opacity(actions.isEmpty ? 0.06 : 0.18), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(position.title(.player))
        .accessibilityValue(AdviceLanguage.player.names(caption + actions))
    }

    private func count(_ title: String, value: Binding<String>) -> some View {
        TextField(title, text: value).keyboardType(.numberPad).focused($typing)
    }

    private func condition(_ title: String, value: Binding<Bool?>) -> some View {
        Picker(title, selection: value) {
            Text("Unsure").tag(Bool?.none)
            Text("Yes").tag(Optional(true))
            Text("No").tag(Optional(false))
        }
    }

    private func resetResult() {
        request = nil
        result = nil
        failure = nil
    }

    private func loadSample() {
        draft = FieldDraft(crop: "Sunbean", target: .dreamcrown, skill: "13", watered: false, pests: true,
                           seeds: "1")
        let tiles: [Tile] = [
            .init(position: .init(row: 1, column: 1), state: .ripe, crop: "Sunbean", grade: .plump),
            .init(position: .init(row: 1, column: 2), state: .ripe, crop: "Sunbean", grade: .strange),
            .init(position: .init(row: 2, column: 1), state: .empty),
            .init(position: .init(row: 2, column: 2), state: .growing, crop: "Sunbean"),
        ]
        draft.tiles = Dictionary(uniqueKeysWithValues: tiles.map { ($0.position, $0) })
    }

    private func openPicture(_ item: PhotosPickerItem?) async {
        guard let item else { return }
        pictureError = nil
        do {
            guard let bytes = try await item.loadTransferable(type: Data.self), let image = UIImage(data: bytes) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            guard !Task.isCancelled, selection == item else { return }
            reference = FieldPicture(item: item, image: image, takenAt: ScreenshotText.captureTime(bytes))
            resetResult()
        } catch {
            guard !Task.isCancelled, selection == item else { return }
            pictureError = String(localized: "Couldn’t open that screenshot. Choose it again or keep entering the field manually.")
            selection = nil
        }
    }

    private func check(_ id: UUID, draft: FieldDraft, fieldSource: (source: CropFieldReport.Source, time: String?)) async {
        do {
            let crop = draft.crop.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !crop.isEmpty else { throw FieldInputError.crop }
            let field = try draft.report(source: fieldSource.source, observedAt: fieldSource.time)
            let next: FieldResult
            if sample {
                let layout = try field.plan(crop: crop, includeUnreportedTiles: false)
                let grade: FarmingGuide.Grade = draft.target == .dreamcrown ? .dreamcrown : .radiantCrown
                let care = sampleGuide?.plan(grade: grade, skill: field.farmingSkill, watered: field.wateredThisStage,
                                             pests: field.pestsPresent, crop: crop, prose: .player)
                let skillStatus = care?.skillStatus ?? .unknown
                let heading = String(localized: "\(crop) · \(draft.target.title(.player))")
                let lines = [heading] + field.report(layout, skillStatus: skillStatus, language: .player)
                    + (care.map { $0.target + $0.care } ?? [])
                next = FieldResult(layout: layout, skillStatus: skillStatus, lines: lines)
            } else {
                let advice = try await CropBreedingAdvice.preview(crop: crop, target: draft.target, field: field,
                                                                includeUnreportedTiles: draft.sparse, language: .player,
                                                                gameLanguage: gameNames.language)
                next = FieldResult(layout: advice.layout, skillStatus: advice.skillStatus, lines: advice.lines)
            }
            guard !Task.isCancelled, request == id else { return }
            result = next
        } catch {
            guard !Task.isCancelled, request == id else { return }
            failure = PlayerError.message(error, fallback: "Couldn’t check this bed. Look over the marked squares and counts and try again.")
        }
    }

    private struct FieldPicture {
        let item: PhotosPickerItem
        let image: UIImage
        let takenAt: Date?
    }

    private struct FieldDraft: Equatable {
        var crop: String
        var target: Target
        var skill: String
        var watered: Bool?
        var pests: Bool?
        var seeds = ""
        var dugPlump = ""
        var dugStrange = ""
        var pickedPlump = ""
        var pickedStrange = ""
        var rows = [1, 2]
        var columns = [1, 2]
        var tiles: [Position: Tile] = [:]
        var sparse = false

        init(crop: String, target: Target, skill: String, watered: Bool?, pests: Bool?, seeds: String = "") {
            self.crop = crop
            self.target = target
            self.skill = skill
            self.watered = watered
            self.pests = pests
            self.seeds = seeds
        }

        init(saved: CropFieldReport.Saved) {
            let field = saved.field
            self.init(crop: saved.crop, target: saved.target, skill: field.farmingSkill.map(String.init) ?? "",
                      watered: field.wateredThisStage, pests: field.pestsPresent, seeds: field.seedsOnHand.map(String.init) ?? "")
            dugPlump = field.dugUpPlants?.plump.map(String.init) ?? ""
            dugStrange = field.dugUpPlants?.strange.map(String.init) ?? ""
            pickedPlump = field.harvestedProduce?.plump.map(String.init) ?? ""
            pickedStrange = field.harvestedProduce?.strange.map(String.init) ?? ""
            tiles = Dictionary(uniqueKeysWithValues: field.tiles.map { ($0.position, $0) })
            rows = Set(field.tiles.map(\.row)).sorted()
            columns = Set(field.tiles.map(\.column)).sorted()
            sparse = true
        }

        func tile(at position: Position) -> Tile {
            tiles[position] ?? Tile(position: position, state: .unknown)
        }

        func report(source: CropFieldReport.Source, observedAt: String?) throws -> CropFieldReport {
            let layout = sparse ? tiles.values.sorted { $0.position < $1.position } : rows.flatMap { row in
                columns.map { column in tile(at: .init(row: row, column: column)) }
            }
            let dug = try stock(dugPlump, dugStrange, wholePlants: true)
            let picked = try stock(pickedPlump, pickedStrange, wholePlants: false)
            return try CropFieldReport(tiles: layout, source: source, observedAt: observedAt,
                                       farmingSkill: whole(skill, String(localized: "Farming Skill"), minimum: 1),
                                       seedsOnHand: whole(seeds, String(localized: "Seeds left")),
                                       wateredThisStage: watered, pestsPresent: pests,
                                       dugUpPlants: dug, harvestedProduce: picked)
        }

        private func stock(_ plump: String, _ strange: String, wholePlants: Bool) throws -> CropFieldReport.Stock? {
            let first = try whole(plump, wholePlants
                                  ? String(localized: "Plump whole plants") : String(localized: "Plump produce"))
            let second = try whole(strange, wholePlants
                                   ? String(localized: "Strange whole plants") : String(localized: "Strange produce"))
            return first == nil && second == nil ? nil : .init(plump: first, strange: second)
        }

        private func whole(_ input: String, _ label: String, minimum: Int = 0) throws -> Int? {
            let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { return nil }
            guard let count = Int(value), count >= minimum else { throw FieldInputError.count(label, minimum) }
            return count
        }
    }

    private enum FieldInputError: LocalizedError, PlayerFacingError {
        case crop, count(String, Int)

        var errorDescription: String? { playerMessage }

        var playerMessage: String {
            switch self {
            case .crop: String(localized: "Enter the base crop you want to grow.")
            case .count(let label, let minimum): String(localized: "Enter a whole number of \(minimum) or more for \(label), or leave it blank.", locale: PlayerLanguage.locale)
            }
        }
    }

    private struct FieldResult {
        let lines: [String]
        var actions: [Position: [String]] = [:]

        init(layout: CropFieldReport.Plan, skillStatus: FarmingGuide.SkillStatus, lines: [String]) {
            self.lines = lines
            let ready = layout.canPlant(with: skillStatus)
            for parent in layout.parents { actions[parent.tile, default: []].append(String(localized: "Protect")) }
            for candidate in layout.candidates {
                let action: String
                switch candidate.action {
                case .sow: action = ready ? String(localized: "Sow if you have seeds") : String(localized: "Possible sowing plot")
                case .keepGrowing: action = String(localized: "Keep growing")
                case .harvestThenCheck: action = String(localized: "Harvest and check")
                }
                actions[candidate.tile, default: []].append(action)
            }
            for tile in layout.checkTiles { actions[tile, default: []].append(String(localized: "Check")) }
            for tile in layout.harvests where actions[tile] == nil { actions[tile] = [String(localized: "Harvest")] }
            for tile in layout.crowns { actions[tile, default: []].append(String(localized: "Keep Crown")) }
            if let replanting = layout.replanting {
                for move in replanting.moves {
                    if let origin = move.fromTile, ready { actions[origin] = [String(localized: "Move whole plant")] }
                    actions[move.parent.tile, default: []].append(ready ? String(localized: "Move parent here") : String(localized: "Possible parent position"))
                }
                for tile in replanting.sowAfterReplanting {
                    actions[tile, default: []].append(ready ? String(localized: "Sow after moving parents") : String(localized: "Possible sowing plot"))
                }
            }
        }
    }

    private struct TileDraft: Identifiable {
        let id: Position
        var state: Tile.State
        var crop: String
        var grade: FarmingGuide.Grade?

        init(_ tile: Tile) {
            id = tile.position
            state = tile.state
            crop = tile.crop ?? ""
            grade = tile.grade
        }

        var tile: Tile {
            let name = crop.trimmingCharacters(in: .whitespacesAndNewlines)
            return Tile(position: id, state: state, crop: state.hasPlant && !name.isEmpty ? name : nil,
                        grade: state.hasPlant ? grade : nil)
        }
    }

    private struct FieldTileEditor: View {
        @State var draft: TileDraft
        let targetCrop: String
        let save: (Tile) -> Void
        let cancel: () -> Void

        var body: some View {
            NavigationStack {
                Form {
                    Picker("Tile state", selection: $draft.state) {
                        ForEach(Tile.State.allCases, id: \.self) { state in Text(state.fieldLabel).tag(state) }
                    }
                    .accessibilityIdentifier("crown-bed-tile-state")
                    if draft.state.hasPlant {
                        TextField("Base crop name", text: $draft.crop)
                        if !targetCrop.isEmpty {
                            Button("Use \(targetCrop)") { draft.crop = targetCrop }
                        }
                        Picker("Grade", selection: $draft.grade) {
                            Text("Unknown").tag(FarmingGuide.Grade?.none)
                            ForEach(FarmingGuide.Grade.allCases, id: \.self) { grade in
                                Text(grade.title(.player)).tag(Optional(grade))
                            }
                        }
                    }
                }
                .navigationTitle(AdviceLanguage.player.usesLocalizedProse
                    ? String(localized: "Row \(draft.id.row), column \(draft.id.column)", locale: PlayerLanguage.locale)
                    : draft.id.label.capitalized)
                .navigationBarTitleDisplayMode(.inline)
                .barStays()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancel) }
                    ToolbarItem(placement: .confirmationAction) { Button("Use tile") { save(draft.tile) } }
                }
            }
        }
    }
}

private extension CropFieldReport.Tile.State {
    var hasPlant: Bool { self == .growing || self == .ripe }

    var fieldLabel: String {
        switch self {
        case .unknown: String(localized: "Unknown")
        case .empty: String(localized: "Empty tilled soil")
        case .untilled: String(localized: "Untilled")
        case .growing: String(localized: "Growing")
        case .ripe: String(localized: "Ripe")
        }
    }
}
