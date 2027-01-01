import PhotosUI
import PlanetCore
import SwiftUI
import UniformTypeIdentifiers

struct TravelingPostcardView: View {
    let scope: PlayGoalScope?
    var stored: MemoryPage?
    @State private var received: TravelingPostcard?
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var displayedPhoto: PhotosPickerItem?
    @State private var image: CGImage?
    @State private var caption: String
    @State private var review: Review?
    @State private var problem: String?

    private struct Review: Identifiable {
        let id = UUID()
        let card: TravelingPostcard
        let showReply: Bool
    }

    init(scope: PlayGoalScope?, picture: CGImage? = nil, caption: String = "", stored: MemoryPage? = nil,
         startingCard: TravelingPostcard? = nil) {
        self.scope = scope
        self.stored = stored
        _image = State(initialValue: picture)
        _caption = State(initialValue: caption)
        _received = State(initialValue: startingCard)
    }

    var body: some View {
        GuideRoom {
            JournalImportButton(title: String(localized: "Open a postcard from Files"), select: open, fileKind: .postcard)
            if let received {
                GuideSection("The postcard that reached you") {
                    if let image = UIImage(data: received.front.picture) {
                        postcardSide(image, caption: received.front.caption, heading: String(localized: "First picture"))
                    }
                    if let reply = received.reply, let image = UIImage(data: reply.picture) {
                        postcardSide(image, caption: reply.caption, heading: String(localized: "Picture reply"))
                    }
                }
            }
            GuideSection(received == nil ? String(localized: "Your picture") : String(localized: "Your picture reply")) {
                PhotosPicker(received == nil ? String(localized: "Choose a picture") : String(localized: "Choose a reply picture"), selection: $selectedPhoto, matching: .images)
                if selectedPhoto != nil {
                    Button("Clear picture choice") {
                        selectedPhoto = nil
                        displayedPhoto = nil
                        image = nil
                        problem = nil
                    }
                }
                if let image, displayedPhoto == selectedPhoto {
                    Image(uiImage: UIImage(cgImage: image)).resizable().scaledToFit()
                        .accessibilityLabel("Your selected postcard picture")
                    TextField("Caption (optional)", text: $caption, axis: .vertical)
                        .accessibilityLabel("Caption (optional)")
                        .accessibilityIdentifier("paired-postcard-caption")
                }
            }
            if let problem { Text(problem) }
            Button("Review postcard") { prepareReview() }
                .disabled((received == nil && image == nil) || displayedPhoto != selectedPhoto)
        }
        .navigationTitle("Paired postcards")
        .sheet(item: $review) { current in
            TravelingPostcardShare(scope: scope, card: current.card, includeReply: current.showReply)
        }
        .task(id: stored?.id) {
            guard let stored, let scope, received == nil else { return }
            do { received = try await MemoryBook.device.openPostcard(on: stored, in: scope) }
            catch { problem = String(localized: "Couldn’t open the postcard saved with this page.") }
        }
        .task(id: selectedPhoto) {
            guard let selectedPhoto else { return }
            do {
                guard let bytes = try await selectedPhoto.loadTransferable(type: Data.self) else { throw TravelingPostcard.Problem.invalidCard }
                let selected = try MemoryBook.preview(bytes, pixels: 1200)
                guard !Task.isCancelled else { return }
                image = selected
                displayedPhoto = selectedPhoto
                problem = nil
            } catch {
                if !Task.isCancelled { problem = String(localized: "Couldn’t open that picture.") }
            }
        }
    }

    private func open(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            received = try TravelingPostcard(file: Data(contentsOf: url, options: .mappedIfSafe))
            selectedPhoto = nil
            displayedPhoto = nil
            image = nil
            caption = ""
            problem = nil
        } catch { problem = String(localized: "Couldn’t read this postcard file.") }
    }

    private func prepareReview() {
        do {
            if let received {
                let card = try image.map { try received.replying(image: $0, caption: caption) } ?? received
                review = Review(card: card, showReply: image != nil)
            } else if let image {
                review = Review(card: try TravelingPostcard(image: image, caption: caption), showReply: false)
            }
        } catch { problem = String(localized: "Couldn’t prepare this postcard picture.") }
    }
}

private func postcardSide(_ image: UIImage, caption: String, heading: String) -> some View {
    VStack(alignment: .leading, spacing: 8) {
        Text(heading).font(.caption.weight(.semibold))
        Image(uiImage: image).resizable().scaledToFit().accessibilityLabel(heading)
        if !caption.isEmpty { Text(caption) }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
}

private struct TravelingPostcardShare: View {
    let scope: PlayGoalScope?
    let card: TravelingPostcard
    @State var includeReply: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var image: JournalShareImage?
    @State private var renderedReply = false
    @State private var exporting = false
    @State private var document: JournalExportDocument?
    @State private var saved: MemoryPage?
    @State private var message: String?
    @State private var saving = false
    @State private var pageID = UUID()

    private var selectedCard: TravelingPostcard { includeReply ? card : card.frontOnly() }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if renderedReply == includeReply, let image, let display = UIImage(data: image.png) {
                        Image(uiImage: display).resizable().scaledToFit().accessibilityLabel("Paired postcard preview")
                        ShareLink(item: image, preview: SharePreview("Planet postcard", image: Image(uiImage: display))) {
                            Text("Share postcard picture")
                        }
                    }
                    if card.reply != nil {
                        Toggle("Include the picture reply", isOn: $includeReply)
                    }
                } footer: {
                    Text("Check the preview for visible names or account details before sharing.")
                }
                Section {
                    ShareLink(item: PostcardAttachment(card: selectedCard), preview: SharePreview("Traveling postcard")) {
                        Text("Share postcard file")
                    }
                    Button("Save postcard to Files") {
                        do {
                            document = JournalExportDocument(data: try selectedCard.file())
                            exporting = true
                        } catch { message = String(localized: "Couldn’t prepare this postcard.") }
                    }
                    if let scope {
                        Button("Keep a private journal copy") { keepPage(in: scope) }.disabled(saving)
                        if let saved {
                            NavigationLink("Open the saved postcard page") { ReviewMemoryPage(scope: scope, page: saved) }
                        }
                    }
                    if let message { Text(message).font(.footnote) }
                }
            }
            .navigationTitle("Share paired postcard")
            .barStays()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
            .journalTransferDirectory()
            .fileExporter(isPresented: $exporting, document: document, contentType: SharedFileFormat.postcard.contentType,
                          defaultFilename: String(localized: "Traveling postcard")) { result in
                switch result {
                case .success: message = String(localized: "Saved traveling postcard.")
                case .failure: message = String(localized: "Couldn’t save the postcard to Files.")
                }
            }
            .task(id: includeReply) { render() }
        }
    }

    @MainActor private func render() {
        let included = includeReply
        let selection = selectedCard
        guard let front = UIImage(data: selection.front.picture) else { return }
        let picture = HStack(alignment: .top, spacing: 18) {
            postcardSide(front, caption: selection.front.caption, heading: String(localized: "First picture"))
            if let reply = selection.reply, let second = UIImage(data: reply.picture) {
                postcardSide(second, caption: reply.caption, heading: String(localized: "Picture reply"))
            }
        }
        .padding(22)
        .foregroundStyle(Color.black)
        .frame(width: selection.reply == nil ? 440 : 770, alignment: .leading)
        .background(Color(red: 0.98, green: 0.96, blue: 0.91))
        let renderer = ImageRenderer(content: picture)
        renderer.scale = 2
        image = renderer.uiImage?.pngData().map { JournalShareImage(png: $0) }
        renderedReply = included
    }

    private func keepPage(in scope: PlayGoalScope) {
        let card = selectedCard
        saving = true
        Task { @MainActor in
            defer { saving = false }
            do {
                saved = try await MemoryBook.device.savePostcard(card, id: pageID, in: scope)
                message = String(localized: "Saved a private postcard page.")
            } catch { message = String(localized: "Couldn’t save this postcard to the journal.") }
        }
    }
}

private struct PostcardAttachment: Transferable {
    let card: TravelingPostcard
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: SharedFileFormat.postcard.contentType) { try $0.card.file() }
            .suggestedFileName(SharedFileFormat.postcard.filename(String(localized: "Traveling postcard")))
        DataRepresentation(exportedContentType: .json) { try $0.card.file() }
            .suggestedFileName(String(localized: "Traveling postcard") + ".json")
    }
}
