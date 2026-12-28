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

/// Fixed paper colours and type sizes, so a friend sees the same card whatever this device's settings are.
private struct GreetingCard: View {
    let message: String
    let closing: String

    var body: some View {
        VStack(spacing: 26) {
            planet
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
