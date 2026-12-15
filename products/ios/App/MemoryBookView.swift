import PhotosUI
import PlanetCore
import SwiftUI

/// A personal book works before sign-in. Imports and viewed Planet Cards retain separate books.
struct MemoryBookView: View {
    let files: DeviceJournal
    let cards: DeviceJournal
    let planets: [FirstMoveView.Planet]
    @State private var selected: FirstMoveView.Planet?
    @State private var loaded: FirstMoveView.Planet?
    @State private var scope: PlayGoalScope?
    @State private var failure = false

    var body: some View {
        VStack(spacing: 0) {
            if !planets.isEmpty {
                Picker("Journal", selection: $selected) {
                    Text("Personal journal").tag(FirstMoveView.Planet?.none)
                    ForEach(planets, id: \.self) { planet in
                        Text(planet.title).tag(Optional(planet))
                    }
                }
                .pickerStyle(.menu)
            }
            if failure {
                Text("Couldn’t open this journal. Choose another or try again.").padding()
                Button("Try again") { Task { await load() } }
            } else if let scope, loaded == selected {
                DatedPages(scope: scope, name: selected?.title ?? "Personal journal").id(scope)
            } else { ProgressView() }
        }
        .navigationTitle("My journal")
        .task(id: selected) { await load() }
    }

    private func load() async {
        scope = nil
        failure = false
        guard let planet = selected else { loaded = nil; scope = .personal; return }
        do {
            let journal = planet.origin == .planetCard ? cards : files
            let id = try await journal.journalID()
            guard selected == planet, !Task.isCancelled else { return }
            loaded = planet
            scope = PlayGoalScope(journalID: id, role: planet.role)
        } catch { if !Task.isCancelled { failure = true } }
    }
}

struct DatedPages: View {
    let scope: PlayGoalScope
    let name: String
    @State private var pages: [MemoryPage] = []
    @State private var query = ""
    @State private var voice = MemoryPage.Voice.all
    @State private var composing = false
    @State private var editing: MemoryPage?
    @State private var failure = false

    var body: some View {
        let matches = pages.filter { $0.matches(query, voice: voice) }
        List {
            Picker("By", selection: $voice) {
                ForEach(MemoryPage.Voice.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            Button("Write a page") { composing = true }
            if failure {
                Button("Couldn’t read these pages. Try again") { Task { await reload() } }
            } else if pages.isEmpty {
                Text("Keep a view you love, a plan for winter or a few words about today.").foregroundStyle(.secondary)
            } else if matches.isEmpty {
                Text("No pages match this search and voice.").foregroundStyle(.secondary)
            }
            ForEach(matches) { page in
                Section {
                    PageContent(scope: scope, page: page, voice: voice)
                    Button("Open page") { editing = page }
                }
            }
        }
        .searchable(text: $query, prompt: "Search the words on these pages")
        .task { await reload() }
        .sheet(isPresented: $composing, onDismiss: { Task { await reload() } }) {
            WriteMemoryPage(scope: scope, name: name) { saved in
                query = ""
                voice = .all
                pages = [saved] + pages.filter { $0.id != saved.id }
            }
        }
        .sheet(item: $editing, onDismiss: { Task { await reload() } }) { page in
            NavigationStack { ReviewMemoryPage(scope: scope, page: page) }
        }
    }

    private func reload() async {
        do {
            pages = try await MemoryBook.device.pages(in: scope)
            failure = false
        } catch { failure = true }
    }
}

private struct PageContent: View {
    let scope: PlayGoalScope
    let page: MemoryPage
    let voice: MemoryPage.Voice

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(page.date.formatted(date: .long, time: .shortened)).font(.subheadline).foregroundStyle(.secondary)
            if !page.title.isEmpty { Text(page.title).font(.title2.bold()) }
            ForEach(page.pictures.indices, id: \.self) { index in
                JournalPicture(scope: scope, page: page, index: index)
            }
            if voice != .agent && !page.playerText.isEmpty {
                Text("Me").font(.caption.bold()).foregroundStyle(.secondary)
                Text(page.playerText)
            }
            if voice != .player && !page.agentNote.isEmpty {
                Text(page.agentName ?? "Agent").font(.caption.bold()).foregroundStyle(.secondary)
                Text(page.agentNote)
            }
            if let correction = page.correction {
                Text("Player correction").font(.caption.bold()).foregroundStyle(.secondary)
                if voice != .agent { Text(correction) }
                else { Text("Open the page to read the correction.") }
            }
            if !page.allowsRecall { Text("Just for me").font(.footnote.bold()) }
        }
        .padding(.vertical, 6)
        .textSelection(.enabled)
    }
}

private struct JournalPicture: View {
    let scope: PlayGoalScope
    let page: MemoryPage
    let index: Int
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
                    .accessibilityLabel("Picture \(index + 1) of \(page.pictures.count) · \(page.title)")
            } else if failed { Text("Couldn’t open the saved picture.") }
            else { ProgressView() }
        }
        .task(id: page.pictures[index]) {
            do {
                let bytes = try await MemoryBook.device.picture(page.pictures[index], on: page, in: scope, forAssistant: false)
                guard !Task.isCancelled else { return }
                image = UIImage(data: bytes)
                failed = image == nil
            } catch { if !Task.isCancelled { failed = true } }
        }
    }
}

struct WriteMemoryPage: View {
    let scope: PlayGoalScope
    let name: String
    var agentNote = ""
    var agentName = "Sprout"
    var onSave: (MemoryPage) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var id = UUID()
    @State private var title = ""
    @State var words = ""
    @State private var privatePage = false
    @State private var backdate = false
    @State private var date = Date()
    @State private var selection: [PhotosPickerItem] = []
    @State private var pictures: [Data] = []
    @State private var reading = false
    @State private var saving = false
    @State private var problem: String?
    @State private var saved: MemoryPage?

    var body: some View {
        NavigationStack {
            if let saved {
                ReviewMemoryPage(scope: scope, page: saved)
            } else {
                Form {
                    Section(name) {
                        TextField("Title (optional)", text: $title)
                        TextField("What happened? Why did it matter?", text: $words, axis: .vertical)
                            .lineLimit(3...10)
                            .accessibilityIdentifier("memory-words")
                        if !agentNote.isEmpty {
                            Text(agentName).font(.headline)
                            Text(agentNote)
                        }
                        Toggle("Choose when it happened", isOn: $backdate)
                        if backdate { DatePicker("When", selection: $date) }
                    }
                    Section {
                        PhotosPicker("Choose pictures", selection: $selection, selectionBehavior: .ordered,
                                     matching: .images, preferredItemEncoding: .current)
                        if reading { ProgressView("Opening pictures…") }
                        ForEach(pictures.indices, id: \.self) { index in
                            if let image = UIImage(data: pictures[index]) {
                                Image(uiImage: image).resizable().scaledToFit().accessibilityLabel("Selected picture \(index + 1)")
                            }
                        }
                        if !selection.isEmpty { Button("Remove pictures") { selection = [] } }
                    } footer: { Text("The journal keeps its own copy of each selected picture on this device.") }
                    Section {
                        Toggle("Keep just for me", isOn: $privatePage)
                    } footer: { Text("Private pages stay in your book and are excluded from future assistant searches.") }
                    if let problem { Text(problem) }
                    Button(saving ? "Saving…" : "Save page") { save() }
                        .disabled(reading || pictures.count != selection.count ||
                                  (words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && pictures.isEmpty && agentNote.isEmpty))
                }
                .navigationTitle("New page")
                .toolbar { Button("Cancel") { dismiss() } }
                .disabled(saving)
                .interactiveDismissDisabled(saving || !words.isEmpty || !selection.isEmpty || !title.isEmpty)
                .task(id: selection) { await loadPhotos() }
            }
        }
    }

    private func loadPhotos() async {
        let picked = selection
        pictures = []
        reading = true
        problem = nil
        do {
            var loaded: [Data] = []
            for item in picked {
                guard let data = try await item.loadTransferable(type: Data.self) else { throw MemoryBook.Problem.unreadableImage }
                try Task.checkCancellation()
                loaded.append(data)
            }
            if !Task.isCancelled { pictures = loaded }
        } catch {
            if !Task.isCancelled { problem = "A picture couldn’t be opened. Choose it again or remove the pictures." }
        }
        if !Task.isCancelled { reading = false }
    }

    private func save() {
        saving = true
        Task {
            defer { saving = false }
            do {
                let result = try await MemoryBook.device.save(id: id, in: scope, title: title, playerText: words,
                    agentNote: agentNote, agentName: agentName, pictures: pictures, happenedAt: backdate ? date : nil,
                    allowsRecall: !privatePage)
                saved = result
                onSave(result)
            } catch { problem = "Couldn’t save this page. Check the pictures and free space, then try again." }
        }
    }
}

private struct ReviewMemoryPage: View {
    let scope: PlayGoalScope
    let page: MemoryPage
    @Environment(\.dismiss) private var dismiss
    @State private var correction = ""
    @State private var privatePage = false
    @State private var deleting = false
    @State private var busy = false
    @State private var failure = false

    var body: some View {
        Form {
            PageContent(scope: scope, page: page, voice: .all)
            Section {
                TextField("My correction", text: $correction, axis: .vertical)
                Toggle("Keep just for me", isOn: $privatePage)
                Button("Save changes") { change(delete: false) }
            } header: { Text("Correct the record") } footer: {
                Text("The original words stay on the page. Start a fresh chat after making a page private. Previous replies and copies may still contain it.")
            }
            if failure { Text("Couldn’t change this page. Reopen it to check for newer changes.") }
            Button("Delete page", role: .destructive) { deleting = true }
        }
        .navigationTitle("Journal page")
        .toolbar { Button("Done") { dismiss() } }
        .disabled(busy)
        .interactiveDismissDisabled(busy)
        .onAppear { correction = page.correction ?? ""; privatePage = !page.allowsRecall }
        .confirmationDialog("Delete this page and its pictures from the journal?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete page", role: .destructive) { change(delete: true) }
        }
    }

    private func change(delete: Bool) {
        busy = true
        Task {
            defer { busy = false }
            do {
                if delete { try await MemoryBook.device.forget(page, in: scope) }
                else { try await MemoryBook.device.revise(page, in: scope, correction: correction, allowsRecall: !privatePage) }
                dismiss()
            } catch { failure = true }
        }
    }
}
