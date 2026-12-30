import PlanetCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension SharedFileFormat {
    var contentType: UTType {
        let identifier = "com.wolfsblvt.petitplanet." + (self == .journal ? "journal-backup" : "shared-" + rawValue)
        return UTType(exportedAs: identifier, conformingTo: self == .journal ? .data : .json)
    }

    func filename(_ name: String) -> String { name + "." + filenameExtension }
}

/// Keep the OS's URL grant even if the scene can't present immediately.
private final class ReceivedFile: Sendable {
    let url: URL
    private let scoped: Bool

    init(_ url: URL) {
        self.url = url
        scoped = url.startAccessingSecurityScopedResource()
    }

    deinit { if scoped { url.stopAccessingSecurityScopedResource() } }

    func read() throws -> OpenedFile {
        try SharedFileFormat.readFile(at: url) { coordinated in
            try OpenedFile.read(coordinated, extensionHint: url.pathExtension)
        }
    }
}

private enum OpenedFile: Sendable {
    case recipe(TravelingRecipe)
    case postcard(TravelingPostcard)
    case invitation(TravelingInvitation)
    case journal
    case plan(Data)
    case readings([PlanetReading])

    static func read(_ url: URL, extensionHint: String) throws -> Self {
        if try SharedFileFormat.isStreamedJournal(at: url) { return .journal }
        let (kind, payload) = try SharedFileFormat.readJSON(at: url, hintedBy: extensionHint)
        if kind == .journal { return .journal }
        guard let data = payload else { throw SharedFileFormat.Problem.damaged(kind) }
        do {
            switch kind {
            case .recipe: return .recipe(try TravelingRecipe(file: data))
            case .postcard: return .postcard(try TravelingPostcard(file: data))
            case .invitation: return .invitation(try TravelingInvitation(file: data))
            case .journal: return .journal
            case .plan: return .plan(data)
            case .readings: return .readings(try PlanetHistory.readProgress(data))
            }
        } catch {
            throw SharedFileFormat.Problem.damaged(kind)
        }
    }
}

/// Present on the receiving scene, over its current sheet or split view, without replacing its navigation.
@MainActor
final class SharedFilePresenter: ObservableObject {
    fileprivate weak var anchor: SharedFilePresentation.Anchor?
    private var pending: [ReceivedFile] = []
    private weak var preview: UIViewController?
    private var waitingForTransition = false

    func open(_ url: URL) {
        guard url.isFileURL else { return }
        pending.append(ReceivedFile(url))
        presentNext()
    }

    fileprivate func presentNext() {
        guard preview == nil, !waitingForTransition, !pending.isEmpty,
              let anchor, let window = anchor.window, window.windowScene?.activationState == .foregroundActive,
              var presenter = window.rootViewController, let makePreview = anchor.makePreview else { return }
        while let next = presenter.presentedViewController { presenter = next }
        if let transition = presenter.transitionCoordinator,
           transition.animate(alongsideTransition: nil, completion: { [weak self] _ in
               self?.waitingForTransition = false
               self?.presentNext()
           }) {
            waitingForTransition = true
            return
        }
        let controller = makePreview(pending.removeFirst()) { [weak self] in self?.close() }
        controller.modalPresentationStyle = .formSheet
        controller.isModalInPresentation = true
        preview = controller
        presenter.present(controller, animated: true)
    }

    private func close() {
        guard let preview else { return }
        preview.presentingViewController?.dismiss(animated: true) { [weak self] in
            self?.preview = nil
            self?.presentNext()
        }
    }
}

struct SharedFilePresentation: UIViewRepresentable {
    let presenter: SharedFilePresenter
    let files: DeviceJournal
    let cards: DeviceJournal
    let readingsImported: ([PlanetReading.Role], Set<PlanetReading.Role>) -> Void
    @Environment(\.gameNames) private var names
    @Environment(\.scenePhase) private var phase

    func makeUIView(context: Context) -> Anchor {
        let view = Anchor()
        view.isUserInteractionEnabled = false
        view.presenter = presenter
        presenter.anchor = view
        return view
    }

    func updateUIView(_ uiView: Anchor, context: Context) {
        let files = files, cards = cards, names = names, readingsImported = readingsImported
        uiView.makePreview = { incoming, close in
            UIHostingController(rootView: SharedFilePreview(incoming: incoming, files: files, cards: cards,
                readingsImported: readingsImported, close: close)
                .gameNames(names).scrollDismissesKeyboard(.interactively))
        }
        if phase == .active { Task { @MainActor in presenter.presentNext() } }
    }

    final class Anchor: UIView {
        weak var presenter: SharedFilePresenter?
        fileprivate var makePreview: ((ReceivedFile, @escaping () -> Void) -> UIViewController)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            Task { @MainActor [weak self] in self?.presenter?.presentNext() }
        }
    }
}

private struct SharedFilePreview: View {
    let incoming: ReceivedFile
    let files: DeviceJournal
    let cards: DeviceJournal
    let readingsImported: ([PlanetReading.Role], Set<PlanetReading.Role>) -> Void
    let close: () -> Void
    @State private var opened: OpenedFile?
    @State private var problem: String?
    @State private var destination: Destination?
    @State private var cardJournal: Destination?
    @State private var planets: [Destination] = []
    @State private var loadedPlanets = false

    private struct Destination: Identifiable {
        let title: String
        let scope: PlayGoalScope
        var id: PlayGoalScope { scope }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let opened {
                    switch opened {
                    case .recipe(let card):
                        TravelingRecipeView(scope: cardJournal?.scope, startingRecipe: card)
                            .toolbar { journalMenu }
                    case .postcard(let card):
                        TravelingPostcardView(scope: cardJournal?.scope, startingCard: card)
                            .toolbar { journalMenu }
                    case .invitation(let card):
                        TravelingInvitationView(scope: cardJournal?.scope, startingCard: card)
                            .toolbar { journalMenu }
                    case .journal:
                        if let destination {
                            MemoryTransferView(scope: destination.scope, name: destination.title, incoming: incoming.url)
                        } else {
                            destinationPicker(String(localized: "Choose a journal"), personal: String(localized: "Personal journal"))
                        }
                    case .plan(let data):
                        if let destination {
                            PlayPlanFiles(journal: .device, scope: destination.scope, readings: [],
                                          sample: false, incomingPlan: data, destinationTitle: destination.title) { _ in }
                        } else {
                            destinationPicker(String(localized: "Choose a play plan"), personal: String(localized: "My device plan"))
                        }
                    case .readings(let readings):
                        SharedReadingsPreview(readings: readings, files: files, didImport: readingsImported)
                    }
                } else if let problem {
                    Text(problem).padding().accessibilityIdentifier("shared-file-problem")
                        .navigationTitle("Open file")
                } else {
                    ProgressView("Opening file…")
                }
            }
            .barStays()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", action: close).accessibilityIdentifier("close-shared-file")
                }
                if destination != nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Choose again") { destination = nil }
                    }
                }
            }
        }
        .task {
            let reader = Task.detached(priority: .userInitiated) { try incoming.read() }
            do {
                let result = try await withTaskCancellationHandler {
                    try await reader.value
                } onCancel: { reader.cancel() }
                try Task.checkCancellation()
                opened = result
            } catch is CancellationError {
                return
            } catch {
                if error is CocoaError, let detail = PlayerError.externalDetail(error) {
                    problem = String(localized: "Files couldn’t open this document. It says: \(detail)")
                } else {
                    problem = PlayerError.message(error, fallback: "This file couldn’t be read, so try opening another copy.")
                }
            }
        }
    }

    private func destinationPicker(_ title: String, personal: String) -> some View {
        List {
            Button(personal) { destination = .init(title: personal, scope: .personal) }
                .accessibilityIdentifier("shared-file-personal")
            ForEach(planets) { choice in
                Button(choice.title) { destination = choice }
            }
            if !loadedPlanets { ProgressView("Opening saved planets…") }
            else if planets.isEmpty { Text("To restore into a planet, save its Planet Card or import its readings first.") }
        }
        .navigationTitle(title)
        .task { await loadPlanets() }
    }

    @ToolbarContentBuilder private var journalMenu: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Menu(cardJournal == nil ? String(localized: "Choose journal") : String(localized: "Journal")) {
                Button("Personal journal") { cardJournal = .init(title: String(localized: "Personal journal"), scope: .personal) }
                ForEach(planets) { choice in
                    Button(choice.title) { cardJournal = choice }
                }
                if cardJournal != nil { Button("Clear journal choice") { cardJournal = nil } }
            }
            .task { await loadPlanets() }
        }
    }

    private func loadPlanets() async {
        guard !loadedPlanets else { return }
        var choices: [Destination] = []
        for (journal, origin) in [(cards, DeviceJournal.Origin.planetCard), (files, .files)] {
            guard let roles = try? await journal.roles(), !roles.isEmpty,
                  let id = try? await journal.journalID() else { continue }
            choices += roles.map { role in
                let planet = FirstMoveView.Planet(origin: origin, role: role)
                return Destination(title: planet.title, scope: .init(journalID: id, role: role))
            }
        }
        guard !Task.isCancelled else { return }
        planets = choices
        loadedPlanets = true
    }
}

private struct SharedReadingsPreview: View {
    let readings: [PlanetReading]
    let files: DeviceJournal
    let didImport: ([PlanetReading.Role], Set<PlanetReading.Role>) -> Void
    @State private var saving = false
    @State private var saved = false
    @State private var failed = false
    @State private var matches: [PlanetHistory.Observation]?
    @State private var checkingMatches = true

    var body: some View {
        let groups = Dictionary(grouping: readings, by: \.role)
        List {
            Section("In this file") {
                ForEach(groups.keys.sorted { ($0.server, $0.uid) < ($1.server, $1.uid) }, id: \.self) { role in
                    LabeledContent("Planet \(role.uid) · \(role.serverTitle)", value: String(localized: "\(groups[role]?.count ?? 0) readings", locale: PlayerLanguage.locale))
                }
            }
            if saved {
                Text("Readings saved under Imported planets.")
            } else {
                Section {
                    Text("Import saves readings under Imported planets. Where planet, source and observation time match, values in this file can replace saved values.")
                    if checkingMatches {
                        ProgressView("Checking saved readings…")
                    } else if let matches {
                        if !matches.isEmpty {
                            DisclosureGroup("Matching saved observations (\(matches.count))") {
                                ForEach(matches, id: \.self) { match in
                                    LabeledContent("Planet \(match.role.uid) · \(match.role.serverTitle)") {
                                        Text("\(match.source) · \(match.observedAt.formatted())")
                                    }
                                }
                            }
                        }
                    } else {
                        Text("Couldn’t check for matching saved observations.")
                    }
                }
                Button("Import these readings") {
                    saving = true
                    Task {
                        defer { saving = false }
                        do {
                            let receipt = try await files.importProgress(readings)
                            didImport(receipt.all, receipt.imported)
                            saved = true
                        } catch { failed = true }
                    }
                }
                .disabled(saving || checkingMatches)
                if failed { Text("Couldn’t save these readings, so try importing them again.") }
            }
        }
        .navigationTitle("Review saved readings")
        .task {
            matches = try? await files.matchingObservations(readings)
            checkingMatches = false
        }
    }
}
