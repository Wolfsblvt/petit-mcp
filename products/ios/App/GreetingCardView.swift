import SwiftUI

/// A card from words alone. The saved picture holds only what the player typed.
struct GreetingCardView: View {
    private struct Words: Equatable {
        var message = ""
        var closing = ""

        var trimmed: Words {
            Words(message: message.trimmingCharacters(in: .whitespacesAndNewlines),
                  closing: closing.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    @State private var words = Words()
    @State private var rendered = Words()
    @State private var picture: JournalShareImage?

    var body: some View {
        GuideRoom {
            Section {
                TextField("Your message", text: $words.message, axis: .vertical)
                    .accessibilityLabel("Your message")
                    .lineLimit(3...8)
                    .accessibilityIdentifier("greeting-message")
                TextField("Second line (optional)", text: $words.closing, axis: .vertical)
                    .accessibilityLabel("Second line (optional)")
                    .accessibilityIdentifier("greeting-closing")
            } footer: {
                Text("A birthday, a thank-you or a hello. Your friend can open the card without this app.")
            }
            if let picture, let image = UIImage(data: picture.png) {
                Section {
                    Image(uiImage: image).resizable().scaledToFit()
                        .listRowInsets(EdgeInsets())
                        .accessibilityLabel("Greeting card preview")
                        .accessibilityValue([rendered.message, rendered.closing].filter { !$0.isEmpty }.joined(separator: "\n"))
                    ShareLink(item: picture, preview: SharePreview("Greeting card", image: Image(uiImage: image))) {
                        Label("Share card", systemImage: "square.and.arrow.up")
                    }
                    .disabled(rendered != words.trimmed)
                }
            }
        }
        .navigationTitle("Greeting card")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: words) {
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            render(words.trimmed)
        }
    }

    @MainActor private func render(_ words: Words) {
        rendered = words
        guard !words.message.isEmpty else {
            picture = nil
            return
        }
        let renderer = ImageRenderer(content: GreetingCard(message: words.message, closing: words.closing))
        renderer.scale = 2
        picture = renderer.uiImage?.pngData().map { JournalShareImage(png: $0) }
    }
}

/// A separate share draft seeded only with the player's words from the journal page.
struct WordsPostcardView: View {
    private enum Card {
        case ready(JournalShareImage, UIImage)
        case tooLong
        case unavailable
    }

    @Environment(\.dismiss) private var dismiss
    @State private var message: String
    @State private var rendered: (message: String, card: Card)?

    init(startingMessage: String) {
        _message = State(initialValue: startingMessage)
    }

    var body: some View {
        let words = message.trimmingCharacters(in: .whitespacesAndNewlines)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    TextField("Your message", text: $message, axis: .vertical)
                        .accessibilityLabel("Your message")
                        .accessibilityIdentifier("words-postcard-message")
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(3...6)
                    Text("When you share, only the picture you see here goes with it.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    if let rendered, rendered.message == words {
                        switch rendered.card {
                        case .ready(let payload, let image):
                            Image(uiImage: image).resizable().scaledToFit()
                                .accessibilityLabel("Postcard preview")
                                .accessibilityValue(rendered.message)
                            ShareLink(item: payload, preview: SharePreview("Planet postcard", image: Image(uiImage: image))) {
                                Label("Share postcard", systemImage: "square.and.arrow.up")
                            }
                            .buttonStyle(.borderedProminent)
                        case .tooLong:
                            Text("Your words don’t fit on one postcard. Shorten your message to share it.")
                        case .unavailable:
                            Text("Couldn’t make the postcard. Close it and open it again to retry.")
                        }
                    }
                }
                .frame(maxWidth: 520, alignment: .leading)
                .padding()
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Postcard")
            .barStays()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
        .task(id: words) {
            guard !words.isEmpty else {
                rendered = nil
                return
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            rendered = (words, renderPostcard(words))
        }
    }

    @MainActor private func renderPostcard(_ words: String) -> Card {
        let renderer = ImageRenderer(content: GreetingCard(message: words, closing: "", illustration: Image("OrbitWorld"))
            .environment(\.colorScheme, .light)
            .dynamicTypeSize(.large))
        // Measure the full card before rasterizing it. A tall image would shrink the words in a chat preview.
        var height: CGFloat?
        renderer.render { size, _ in height = size.height }
        guard let height else { return .unavailable }
        guard height <= 560 else { return .tooLong }
        renderer.scale = 2
        guard let png = renderer.uiImage?.pngData(), let preview = UIImage(data: png) else { return .unavailable }
        return .ready(JournalShareImage(png: png), preview)
    }
}

/// Fixed paper colours and type sizes, so a friend sees the same card whatever this device's settings are.
private struct GreetingCard: View {
    let message: String
    let closing: String
    var illustration: Image? = nil

    var body: some View {
        VStack(spacing: 26) {
            if let illustration {
                illustration.resizable().scaledToFit().frame(width: 84, height: 84)
            } else {
                planet
            }
            Text(message).font(.system(size: 28, design: .serif))
            if !closing.isEmpty {
                Text(closing).font(.system(size: 21, design: .serif)).foregroundStyle(Color(red: 0.31, green: 0.44, blue: 0.34))
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(Color(red: 0.16, green: 0.15, blue: 0.12))
        .padding(.horizontal, 44)
        .padding(.vertical, 52)
        .frame(width: 520)
        .background(Color(red: 0.99, green: 0.98, blue: 0.94))
    }

    /// The little planet from the printed book's cover.
    private var planet: some View {
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [Color(red: 0.95, green: 0.87, blue: 0.64), Color(red: 0.79, green: 0.64, blue: 0.35),
                                              Color(red: 0.55, green: 0.42, blue: 0.22)],
                                     center: UnitPoint(x: 0.35, y: 0.3), startRadius: 2, endRadius: 66))
                .frame(width: 80, height: 80)
            Ellipse()
                .stroke(Color(red: 0.31, green: 0.44, blue: 0.34), lineWidth: 2)
                .frame(width: 140, height: 13)
                .rotationEffect(.degrees(-14))
        }
        .frame(height: 84)
    }
}
