import SwiftUI
import PlanetCore

struct OrbitHomeAction: View {
    let title: String
    let symbol: String

    var body: some View {
        let label = Label(title, systemImage: symbol)
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 48)
            .padding(.horizontal, 8)
            .foregroundStyle(.white)
        if #available(iOS 26, *) {
            label.glassEffect(.regular.interactive(), in: .rect(cornerRadius: 18))
        } else {
            label.background(.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 18))
        }
    }
}

enum OrbitPalette {
    static var sky: LinearGradient {
        LinearGradient(colors: [Color(red: 0.10, green: 0.12, blue: 0.29),
                                Color(red: 0.16, green: 0.22, blue: 0.44),
                                Color(red: 0.08, green: 0.34, blue: 0.39)], startPoint: .top, endPoint: .bottom)
    }
}

/// An illustrated opening to the real journal. Its places are remembered names, not game-map coordinates.
struct OrbitHomeCover<Actions: View>: View {
    let initial: FirstMoveView.Planet?
    let files: DeviceJournal
    let cards: DeviceJournal
    @Binding var bearing: Double
    let loading: Bool
    let readingRevision: Int
    @ViewBuilder let actions: () -> Actions
    private struct ReadingSelection: Hashable {
        let planet: FirstMoveView.Planet?
        let revision: Int
    }

    @State private var scope = PlayGoalScope.personal
    @State private var reading: PlanetReading?
    @State private var landmarks: [JournalLandmark] = []
    @GestureState private var drag = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var name: String { reading?.planetName ?? (initial.map { "Planet \($0.role.uid)" } ?? "Dear Little Planet") }

    var body: some View {
        VStack(spacing: 12) {
            VStack(spacing: 4) {
                Text(name).font(.system(.largeTitle, design: .rounded, weight: .heavy)).multilineTextAlignment(.center)
                    .accessibilityIdentifier("orbit-planet-name")
                if let reading {
                    Text("\(reading.source) · \(reading.observedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.footnote).foregroundStyle(.white.opacity(0.85))
                } else if !loading {
                    Text(initial == nil ? "Personal journal" : "No saved reading available").font(.subheadline).foregroundStyle(.white.opacity(0.85))
                }
            }
            planet
            if !landmarks.isEmpty {
                HStack(spacing: 16) {
                    Button { turn(1) } label: { Image(systemName: "arrow.counterclockwise") }
                        .accessibilityLabel("Turn planet left")
                    Text("Places from your journal").font(.caption)
                    Button { turn(-1) } label: { Image(systemName: "arrow.clockwise") }
                        .accessibilityLabel("Turn planet right")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white.opacity(0.9))
            }
            actions()
        }
        .padding(20)
        .foregroundStyle(.white)
        .background {
            OrbitPalette.sky
                .overlay(alignment: .topLeading) {
                    RadialGradient(colors: [Color(red: 0.50, green: 0.36, blue: 0.57).opacity(0.6), .clear],
                                   center: .topLeading, startRadius: 0, endRadius: 240)
                }
                .overlay {
                    Canvas { context, size in
                        for index in 0..<23 {
                            let x = size.width * (0.05 + Double((index * 37) % 91) / 100)
                            let y = size.height * (0.03 + Double((index * 23) % 53) / 100)
                            let radius = index.isMultiple(of: 7) ? 1.7 : 0.8
                            context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: radius * 2, height: radius * 2)),
                                         with: .color(.white.opacity(index.isMultiple(of: 7) ? 0.65 : 0.26)))
                        }
                    }.allowsHitTesting(false).accessibilityHidden(true)
                }
        }
        .clipShape(RoundedRectangle(cornerRadius: 32, style: .continuous))
        .environment(\.colorScheme, .dark)
        .task(id: ReadingSelection(planet: initial, revision: readingRevision)) {
            let chosenScope: PlayGoalScope
            var chosenReading: PlanetReading?
            if let initial {
                let journal = initial.origin == .planetCard ? cards : files
                guard let id = try? await journal.journalID() else { return }
                chosenScope = .init(journalID: id, role: initial.role)
                chosenReading = try? await journal.latest(for: initial.role)
            } else { chosenScope = .personal }
            let selectedPlaces = (try? await MemoryBook.device.landmarks(in: chosenScope)) ?? []
            guard !Task.isCancelled else { return }
            scope = chosenScope
            reading = chosenReading
            landmarks = selectedPlaces
        }
    }

    private var planet: some View {
        GeometryReader { geometry in
            let diameter = min(geometry.size.width * 0.76, geometry.size.height * 0.93)
            let center = CGPoint(x: geometry.size.width / 2, y: geometry.size.height / 2)
            ZStack {
                OrbitLandscape(rotation: bearing + drag)
                    .frame(width: diameter, height: diameter)
                    .position(center)
                    .accessibilityHidden(true)
                Ellipse().stroke(Color(red: 1, green: 0.83, blue: 0.50).opacity(0.8), lineWidth: 1.5)
                    .frame(width: diameter * 1.24, height: diameter * 0.38)
                    .rotationEffect(.degrees(-19))
                    .position(center)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                let visible = visiblePlaces(diameter: diameter)
                ForEach(visible, id: \.landmark.id) { pin in
                    NavigationLink {
                        DatedPages(scope: scope, name: name, startingAt: pin.landmark.name)
                    } label: {
                        Text(pin.landmark.name).font(.caption.weight(.semibold)).lineLimit(1)
                            .padding(.horizontal, 10).padding(.vertical, 7)
                            .foregroundStyle(Color(red: 0.16, green: 0.12, blue: 0.24))
                            .background(Color(red: 1, green: 0.91, blue: 0.69), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .position(x: center.x + pin.x, y: center.y + pin.y)
                    .accessibilityLabel("Open \(pin.landmark.name)")
                }
            }
            .contentShape(Rectangle())
            .simultaneousGesture(DragGesture(minimumDistance: 14)
                .updating($drag) { value, state, _ in
                    if abs(value.translation.width) > abs(value.translation.height) {
                        state = Double(value.translation.width / max(100, diameter)) * .pi
                    }
                }
                .onEnded { value in
                    if abs(value.translation.width) > abs(value.translation.height) {
                        withAnimation(reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.78)) {
                            bearing += Double(value.translation.width / max(100, diameter)) * .pi
                        }
                    }
                })
        }
        .frame(height: 238)
    }

    private struct PlacePin {
        let landmark: JournalLandmark
        let x: CGFloat
        let y: CGFloat
    }

    private func visiblePlaces(diameter: CGFloat) -> [PlacePin] {
        guard !landmarks.isEmpty else { return [] }
        var visible: [PlacePin] = []
        for (index, landmark) in landmarks.enumerated() {
            let angle = 2 * Double.pi * Double(index) / Double(landmarks.count) + bearing + drag
            guard cos(angle) > 0 else { continue }
            let candidate = PlacePin(landmark: landmark, x: CGFloat(sin(angle)) * diameter * 0.36,
                                     y: CGFloat(index % 3 - 1) * diameter * 0.18)
            if !visible.contains(where: { hypot($0.x - candidate.x, $0.y - candidate.y) < 76 }) {
                visible.append(candidate)
            }
            if visible.count == 3 { break }
        }
        return visible
    }

    private func turn(_ direction: Double) {
        withAnimation(reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.78)) {
            bearing += direction * 2 * .pi / Double(max(landmarks.count, 1))
        }
    }
}

/// Native original illustration, adapted from the product's existing quiet globe and Orbit concept.
private struct OrbitLandscape: View {
    let rotation: Double

    var body: some View {
        ZStack {
            Circle().fill(RadialGradient(colors: [Color(red: 0.86, green: 0.94, blue: 0.66),
                                                  Color(red: 0.28, green: 0.68, blue: 0.52),
                                                  Color(red: 0.08, green: 0.31, blue: 0.40)],
                                         center: .init(x: 0.24, y: 0.2), startRadius: 0, endRadius: 210))
            Canvas { graphics, size in
                var context = graphics
                let d = size.width
                context.clip(to: Path(ellipseIn: CGRect(origin: .zero, size: size)))
                let shift = CGFloat(sin(rotation)) * d * 0.22
                let greens = [Color(red: 0.61, green: 0.83, blue: 0.47), Color(red: 0.23, green: 0.56, blue: 0.39),
                              Color(red: 0.36, green: 0.71, blue: 0.48)]
                let blobs: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [(0.12,0.25,0.55,0.3), (0.52,0.13,0.55,0.25),
                    (0.06,0.64,0.52,0.25), (0.48,0.58,0.54,0.30), (0.25,0.83,0.62,0.18)]
                for (index, blob) in blobs.enumerated() {
                    let bounds = CGRect(x: blob.0 * d + shift, y: blob.1 * d, width: blob.2 * d, height: blob.3 * d)
                    context.fill(Path(ellipseIn: bounds), with: .color(greens[index % greens.count].opacity(0.8)))
                }
                var river = Path()
                river.move(to: CGPoint(x: -d * 0.1, y: d * 0.42))
                river.addCurve(to: CGPoint(x: d * 1.1, y: d * 0.64), control1: CGPoint(x: d * 0.28 + shift, y: d * 0.76),
                               control2: CGPoint(x: d * 0.65 + shift, y: d * 0.23))
                context.stroke(river, with: .color(Color(red: 0.17, green: 0.50, blue: 0.54)), style: StrokeStyle(lineWidth: d * 0.097, lineCap: .round))
                context.stroke(river, with: .color(Color(red: 0.42, green: 0.83, blue: 0.81)), style: StrokeStyle(lineWidth: d * 0.072, lineCap: .round))
                context.stroke(river, with: .color(.white.opacity(0.43)), lineWidth: d * 0.009)
                for index in 0..<12 {
                    let x = d * (0.18 + CGFloat((index * 37) % 61) / 100) + shift * 0.8
                    let y = d * (index.isMultiple(of: 2) ? 0.27 : 0.71) + CGFloat(index % 3) * d * 0.035
                    var tree = Path()
                    tree.move(to: CGPoint(x: x, y: y - d * 0.04))
                    tree.addLine(to: CGPoint(x: x - d * 0.021, y: y + d * 0.02))
                    tree.addLine(to: CGPoint(x: x + d * 0.021, y: y + d * 0.02))
                    tree.closeSubpath()
                    context.fill(tree, with: .color(Color(red: 0.09, green: 0.36, blue: 0.32)))
                }
                let clouds: [(CGFloat, CGFloat, CGFloat)] = [(0.04,0.12,0.42), (0.52,0.28,0.32), (0.27,0.89,0.52)]
                for (x, y, w) in clouds {
                    let bounds = CGRect(x: x * d - shift * 0.4, y: y * d, width: w * d, height: d * 0.055)
                    context.fill(Path(ellipseIn: bounds), with: .color(.white.opacity(0.38)))
                }
            }
            Circle().fill(RadialGradient(colors: [.clear, Color(red: 0.05, green: 0.12, blue: 0.26).opacity(0.8)],
                                         center: .init(x: 0.28, y: 0.22), startRadius: 65, endRadius: 170))
            Circle().strokeBorder(Color(red: 0.65, green: 0.94, blue: 0.91).opacity(0.5), lineWidth: 1.5)
        }
        .clipShape(Circle())
        .shadow(color: Color(red: 0.42, green: 0.85, blue: 0.73).opacity(0.3), radius: 24)
    }
}
