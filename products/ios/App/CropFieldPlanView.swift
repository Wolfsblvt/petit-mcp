import PlanetCore
import PlanetTools
import PhotosUI
import SwiftUI
import UIKit

/// An editable observation for this visit, shared with the local Crown planner.
struct CropFieldPlanView: View {
    private typealias Position = CropFieldReport.Position
    private typealias Tile = CropFieldReport.Tile
    private typealias Target = CropBreedingAdvice.Target

    private static let initialSize = 2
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
    @FocusState private var typing: Bool

    init(crop: String, grade: FarmingGuide.Grade, skill: Int?, watered: Bool?, pests: Bool?,
         sample: Bool, sampleGuide: FarmingGuide?) {
        self.sample = sample
        self.sampleGuide = sampleGuide
        _draft = State(initialValue: FieldDraft(crop: crop, target: grade == .radiantCrown ? .radiantCrown : .dreamcrown,
                                                skill: skill.map(String.init) ?? "", watered: watered, pests: pests))
    }

    var body: some View {
        List {
            Section("Crop and target") {
                TextField("Base crop name in English", text: $draft.crop).focused($typing)
                Picker("Crown grade", selection: $draft.target) {
                    ForEach(Target.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                if sample { Button("Try the sample bed", action: loadSample) }
            }
            Section("Field layout") {
                Text("Add rows and columns to match your field. Tap a tile to enter what you can confirm.")
                    .font(.footnote)
                grid
                HStack {
                    Button("Add row") { draft.rows += 1 }
                    Spacer()
                    Button("Add column") { draft.columns += 1 }
                }
                .buttonStyle(.borderless)
                if !sample {
                    PhotosPicker(selection: $selection, matching: .images) {
                        Text(reference == nil ? "Choose a field screenshot" : "Choose another screenshot")
                    }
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
                    count("Seeds left", value: $draft.seeds)
                    count("Plump whole plants already dug up", value: $draft.dugPlump)
                    count("Strange whole plants already dug up", value: $draft.dugStrange)
                    count("Plump harvested produce", value: $draft.pickedPlump)
                    count("Strange harvested produce", value: $draft.pickedStrange)
                    count("Farming Skill", value: $draft.skill)
                    condition("Watered this stage?", value: $draft.watered)
                    condition("Pests present?", value: $draft.pests)
                }
                Button("Check breeding layout") {
                    typing = false
                    result = nil
                    failure = nil
                    request = UUID()
                }
                if request != nil, result == nil, failure == nil { ProgressView("Checking the field…") }
                if let failure { Text(failure) }
            }
            if let result {
                Section("What to do in the field") {
                    ForEach(result.lines.indices, id: \.self) { index in
                        let line = result.lines[index]
                        if let url = URL(string: line), url.scheme == "https" {
                            Link(url.host ?? "Farming reference", destination: url)
                        } else {
                            Text(line).textSelection(.enabled)
                        }
                    }
                }
            }
        }
        .navigationTitle("Plan a Crown bed")
        .scrollDismissesKeyboard(.immediately)
        .onChange(of: draft) { _ in resetResult() }
        .task(id: request) {
            guard let request else { return }
            await check(request, draft: draft, reference: reference)
        }
        .task(id: selection) { await openPicture(selection) }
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

    private var grid: some View {
        ScrollView(.horizontal) {
            Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow {
                    Color.clear.frame(width: 26, height: 1).accessibilityHidden(true)
                    ForEach(1...draft.columns, id: \.self) { Text("\($0)").font(.caption).accessibilityHidden(true) }
                }
                ForEach(1...draft.rows, id: \.self) { row in
                    GridRow {
                        Text("\(row)").font(.caption).accessibilityHidden(true)
                        ForEach(1...draft.columns, id: \.self) { column in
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
        let caption = [tile.state.fieldLabel, tile.crop, tile.grade?.label].compactMap { $0 }
        return Button {
            typing = false
            editing = TileDraft(tile)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(tile.state.fieldLabel).font(.subheadline)
                if let crop = tile.crop { Text(crop).font(.caption) }
                if let grade = tile.grade { Text(grade.label).font(.caption) }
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
        .accessibilityLabel(position.label)
        .accessibilityValue((caption + actions).joined(separator: ", "))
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
            reference = FieldPicture(image: image, takenAt: ScreenshotText.captureTime(bytes))
            resetResult()
        } catch {
            guard !Task.isCancelled, selection == item else { return }
            pictureError = "Couldn’t open that screenshot. Choose it again or keep entering the field manually."
            selection = nil
        }
    }

    private func check(_ id: UUID, draft: FieldDraft, reference: FieldPicture?) async {
        do {
            let crop = draft.crop.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !crop.isEmpty else { throw FieldInputError.crop }
            let field = try draft.report(reference)
            let next: FieldResult
            if sample {
                let layout = try field.plan(crop: crop, includeUnreportedTiles: false)
                let grade: FarmingGuide.Grade = draft.target == .dreamcrown ? .dreamcrown : .radiantCrown
                let care = sampleGuide?.plan(grade: grade, skill: field.farmingSkill, watered: field.wateredThisStage,
                                             pests: field.pestsPresent, crop: crop)
                let lines = ["\(crop) · \(draft.target.label)"] + field.report(layout)
                    + (care.map { $0.target + $0.care } ?? [])
                next = FieldResult(layout: layout, lines: lines)
            } else {
                let advice = try await CropBreedingAdvice.preview(crop: crop, target: draft.target, field: field,
                                                                includeUnreportedTiles: false)
                next = FieldResult(layout: advice.layout, lines: advice.lines)
            }
            guard !Task.isCancelled, request == id else { return }
            result = next
        } catch {
            guard !Task.isCancelled, request == id else { return }
            failure = error.localizedDescription
        }
    }

    private struct FieldPicture {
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
        var rows = initialSize
        var columns = initialSize
        var tiles: [Position: Tile] = [:]

        func tile(at position: Position) -> Tile {
            tiles[position] ?? Tile(position: position, state: .unknown)
        }

        func report(_ picture: FieldPicture?) throws -> CropFieldReport {
            let layout = (1...rows).flatMap { row in
                (1...columns).map { column in tile(at: .init(row: row, column: column)) }
            }
            return try CropFieldReport(tiles: layout, source: picture == nil ? .playerReport : .screenshot,
                                       observedAt: picture?.takenAt?.ISO8601Format(),
                                       farmingSkill: whole(skill, "Farming Skill", minimum: 1),
                                       seedsOnHand: whole(seeds, "Seeds left"),
                                       wateredThisStage: watered, pestsPresent: pests,
                                       dugUpPlants: .init(plump: whole(dugPlump, "Plump whole plants"),
                                                          strange: whole(dugStrange, "Strange whole plants")),
                                       harvestedProduce: .init(plump: whole(pickedPlump, "Plump produce"),
                                                               strange: whole(pickedStrange, "Strange produce")))
        }

        private func whole(_ input: String, _ label: String, minimum: Int = 0) throws -> Int? {
            let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { return nil }
            guard let count = Int(value), count >= minimum else { throw FieldInputError.count(label, minimum) }
            return count
        }
    }

    private enum FieldInputError: LocalizedError {
        case crop, count(String, Int)

        var errorDescription: String? {
            switch self {
            case .crop: "Enter the base crop you want to grow."
            case .count(let label, let minimum): "Enter a whole number of \(minimum) or more for \(label), or leave it blank."
            }
        }
    }

    private struct FieldResult {
        let lines: [String]
        var actions: [Position: [String]] = [:]

        init(layout: CropFieldReport.Plan, lines: [String]) {
            self.lines = lines
            for parent in layout.parents { actions[parent.tile, default: []].append("Protect") }
            for candidate in layout.candidates {
                let action: String
                switch candidate.action {
                case .sow: action = "Sow if you have seeds"
                case .keepGrowing: action = "Keep growing"
                case .harvestThenCheck: action = "Harvest and check"
                }
                actions[candidate.tile, default: []].append(action)
            }
            for tile in layout.checkTiles { actions[tile, default: []].append("Check") }
            for tile in layout.harvests where actions[tile] == nil { actions[tile] = ["Harvest"] }
            for tile in layout.crowns { actions[tile, default: []].append("Keep Crown") }
            if let replanting = layout.replanting {
                for move in replanting.moves {
                    if let origin = move.fromTile { actions[origin] = ["Move whole plant"] }
                    actions[move.parent.tile, default: []].append("Move parent here")
                }
                for tile in replanting.sowAfterReplanting { actions[tile, default: []].append("Sow after moving parents") }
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
                                Text(grade.label).tag(Optional(grade))
                            }
                        }
                    }
                }
                .navigationTitle(draft.id.label.capitalized)
                .navigationBarTitleDisplayMode(.inline)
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
        case .unknown: "Unknown"
        case .empty: "Empty tilled soil"
        case .untilled: "Untilled"
        case .growing: "Growing"
        case .ripe: "Ripe"
        }
    }
}
