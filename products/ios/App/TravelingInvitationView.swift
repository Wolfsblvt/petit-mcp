import PlanetCore
import SwiftUI
import UniformTypeIdentifiers

struct TravelingInvitationView: View {
    let scope: PlayGoalScope?
    @State private var kind = TravelingInvitation.Kind.outing
    @State private var title: String
    @State private var prompt: String
    @State private var received: TravelingInvitation?
    @State private var reply = ""
    @State private var review: Review?
    @State private var problem: String?

    private struct Review: Identifiable {
        let id = UUID()
        let card: TravelingInvitation
        let includeReply: Bool
    }

    init(scope: PlayGoalScope?, seedTitle: String = "", seedPrompt: String = "", startingCard: TravelingInvitation? = nil) {
        self.scope = scope
        _title = State(initialValue: seedTitle)
        _prompt = State(initialValue: seedPrompt)
        _received = State(initialValue: startingCard)
    }

    var body: some View {
        GuideRoom {
            JournalImportButton(title: String(localized: "Open an invitation from Files"), select: open, fileKind: .invitation)
            if let received {
                Section {
                    InvitationPaper(card: received)
                    TextField("Your reply", text: $reply, axis: .vertical)
                        .accessibilityLabel("Your reply")
                        .lineLimit(4...9)
                        .accessibilityIdentifier("invitation-reply")
                } header: {
                    GuideHeading("The invitation that reached you")
                }
                Button("Make another invitation") {
                    self.received = nil
                    reply = ""
                    problem = nil
                }
            } else {
                Section {
                    Picker("Kind", selection: $kind) {
                        ForEach(TravelingInvitation.Kind.allCases, id: \.self) { Text($0.title(copy: .player)).tag($0) }
                    }
                    TextField("Title", text: $title).accessibilityIdentifier("invitation-title")
                    TextField("What would you like your friend to try?", text: $prompt, axis: .vertical)
                        .accessibilityLabel("What would you like your friend to try?")
                        .lineLimit(4...9)
                        .accessibilityIdentifier("invitation-prompt")
                }
            }
            if let problem { Text(problem).foregroundStyle(.secondary) }
            Button("Review invitation") { prepareReview() }.guideRoomMainButton()
        }
        .navigationTitle("Traveling invitations")
        .sheet(item: $review) { current in
            InvitationShare(scope: scope, card: current.card, includeReply: current.includeReply)
        }
    }

    private func open(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            received = try TravelingInvitation(file: Data(contentsOf: url, options: .mappedIfSafe))
            reply = ""
            problem = nil
        } catch { problem = String(localized: "Couldn’t open this invitation. Choose a traveling invitation file.") }
    }

    private func prepareReview() {
        do {
            let answer = reply.trimmingCharacters(in: .whitespacesAndNewlines)
            if let received {
                let card = answer.isEmpty ? received : try received.replying(answer)
                review = Review(card: card, includeReply: !answer.isEmpty)
            } else {
                review = Review(card: try .init(kind: kind, title: title, prompt: prompt), includeReply: false)
            }
            problem = nil
        } catch { problem = String(localized: "Give your invitation a title and something for your friend to try.") }
    }
}

private struct InvitationPaper: View {
    let card: TravelingInvitation
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(card.kind.title(copy: .player).uppercased(with: PlayerLanguage.locale)).font(.caption.weight(.semibold)).tracking(1.6)
            Text(card.title).font(.system(.title, design: .serif).weight(.medium))
                .accessibilityAddTraits(.isHeader)
            Text(card.prompt).font(.body).lineLimit(compact ? 11 : nil)
            if let reply = card.reply {
                Divider()
                Text("A reply").font(.caption.weight(.semibold))
                Text(reply).font(.body).lineLimit(compact ? 6 : nil)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(22)
        .foregroundStyle(Color(red: 0.13, green: 0.22, blue: 0.25))
        .background(Color(red: 0.93, green: 0.96, blue: 0.90), in: RoundedRectangle(cornerRadius: 18))
    }
}

private struct InvitationShare: View {
    let scope: PlayGoalScope?
    let card: TravelingInvitation
    @Environment(\.dismiss) private var dismiss
    @State var includeReply: Bool
    @State private var picture: Picture?
    @State private var file: JournalExportDocument?
    @State private var exporting = false
    @State private var saving = false
    @State private var saved: MemoryPage?
    @State private var message: String?
    @State private var pageID = UUID()

    private struct Picture {
        let includesReply: Bool
        let image: JournalShareImage
    }

    private var selection: TravelingInvitation { includeReply ? card : card.invitationOnly() }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    InvitationPaper(card: selection).listRowInsets(EdgeInsets())
                    if card.reply != nil {
                        Toggle("Include the reply", isOn: $includeReply)
                    }
                }
                Section {
                    ShareLink(item: selection.readableCard) { Text("Share readable invitation") }
                    ShareLink(item: InvitationAttachment(card: selection), preview: SharePreview(selection.title)) {
                        Text("Share invitation file")
                    }
                    if let picture, picture.includesReply == includeReply, let image = UIImage(data: picture.image.png) {
                        DisclosureGroup("Picture preview") {
                            Image(uiImage: image).resizable().scaledToFit()
                                .accessibilityLabel("Invitation picture for \(selection.title)")
                            ShareLink(item: picture.image, preview: SharePreview(selection.title, image: Image(uiImage: image))) {
                                Text("Share invitation picture")
                            }
                        }
                    }
                    Button("Save invitation to Files") {
                        do {
                            file = JournalExportDocument(data: try selection.file())
                            exporting = true
                        } catch { message = String(localized: "Couldn’t prepare this invitation.") }
                    }
                    if let scope {
                        Button("Keep a private journal copy") { keepPage(in: scope) }.disabled(saving)
                        if let saved {
                            NavigationLink("Open the saved invitation page") {
                                ReviewMemoryPage(scope: scope, page: saved)
                            }
                        }
                    }
                    if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
                }
            }
            .navigationTitle("Share invitation")
            .barStays()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
            .journalTransferDirectory()
            .fileExporter(isPresented: $exporting, document: file, contentType: SharedFileFormat.invitation.contentType,
                          defaultFilename: String(localized: "Traveling invitation")) { result in
                switch result {
                case .success(let url): message = String(localized: "Saved as \(url.lastPathComponent)")
                case .failure: message = String(localized: "Couldn’t save the invitation to Files.")
                }
            }
            .task(id: includeReply) { makePicture() }
        }
    }

    @MainActor private func makePicture() {
        let included = includeReply
        let renderer = ImageRenderer(content: InvitationPaper(card: selection, compact: true).frame(width: 440))
        renderer.scale = 2
        picture = renderer.uiImage?.pngData().map { Picture(includesReply: included, image: JournalShareImage(png: $0)) }
    }

    private func keepPage(in scope: PlayGoalScope) {
        let chosen = selection
        saving = true
        Task { @MainActor in
            defer { saving = false }
            do {
                saved = try await MemoryBook.device.save(id: pageID, in: scope, title: chosen.title,
                    allowsRecall: false, travelingInvitation: chosen)
                message = String(localized: "Saved a private journal page.")
            } catch { message = String(localized: "Couldn’t save this invitation to the journal.") }
        }
    }
}

private struct InvitationAttachment: Transferable {
    let card: TravelingInvitation

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: SharedFileFormat.invitation.contentType) { try $0.card.file() }
            .suggestedFileName(SharedFileFormat.invitation.filename(String(localized: "Traveling invitation")))
        DataRepresentation(exportedContentType: .json) { try $0.card.file() }
            .suggestedFileName(String(localized: "Traveling invitation") + ".json")
    }
}
