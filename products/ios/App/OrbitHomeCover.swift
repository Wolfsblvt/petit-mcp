import SwiftUI
import PlanetCore

struct OrbitHomeAction: View {
    let title: String
    let symbol: String?
    let prominent: Bool

    init(title: String, symbol: String? = nil, prominent: Bool = false) {
        self.title = title
        self.symbol = symbol
        self.prominent = prominent
    }

    @ViewBuilder private var content: some View {
        // A Label wraps its words around the icon at the largest text sizes and cuts a letter off.
        if let symbol {
            HStack(spacing: 10) {
                Image(systemName: symbol).accessibilityHidden(true)
                Text(title)
            }
        } else { Text(title) }
    }

    var body: some View {
        let label = content
            .font(.subheadline.weight(.semibold))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: 48)
            .contentShape(Rectangle())
            .foregroundStyle(prominent ? OrbitPalette.honeyInk : .white)
        if prominent {
            label.background(OrbitPalette.honey, in: RoundedRectangle(cornerRadius: 18))
        } else if #available(iOS 26, *) {
            label.glassEffect(.regular.interactive(), in: .rect(cornerRadius: 18))
        } else {
            label.background(.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 18))
        }
    }
}

enum OrbitPalette {
    static let honey = Color(red: 1, green: 0.81, blue: 0.36)
    static let paper = Color(red: 1, green: 245.0 / 255, blue: 214.0 / 255)
    static let honeyInk = Color(red: 0.19, green: 0.13, blue: 0.23)

    static let night = Color(red: 0.10, green: 0.12, blue: 0.29)
    static let navigationGlass = Color(red: 0.37, green: 0.47, blue: 0.74)
    /// A panel over the sky. It darkens the horizon enough for grey text; a lighter panel does not.
    static let panel = night.opacity(0.4)
    static let dayHorizon = Color(red: 0.08, green: 0.34, blue: 0.39)
    static let lateHorizon = Color(red: 16.0 / 255, green: 41.0 / 255, blue: 63.0 / 255)

    static var sky: LinearGradient {
        LinearGradient(colors: [night,
                                Color(red: 0.16, green: 0.22, blue: 0.44),
                                dayHorizon], startPoint: .top, endPoint: .bottom)
    }

    static var lateSky: LinearGradient {
        LinearGradient(colors: [Color(red: 8.0 / 255, green: 11.0 / 255, blue: 36.0 / 255),
                                Color(red: 16.0 / 255, green: 26.0 / 255, blue: 68.0 / 255),
                                lateHorizon],
                       startPoint: .top, endPoint: .bottom)
    }

    static func usesLateSky(at date: Date, firstEvening: Bool) -> Bool {
        let hour = Calendar.current.component(.hour, from: date)
        return firstEvening || hour >= 21 || hour < 5
    }
}

/// One next step drawn from the open planet's plan or a currently confirmed price target.
private struct OrbitVisitCue: View {
    @Environment(\.gameNames) private var gameNames
    let scope: PlayGoalScope
    let readingRevision: Int
    let market: HomeShopReading?
    let prominent: Bool
    let openToday: () -> Void
    let openMarket: () -> Void
    let currentToday: Bool
    @ObservedObject var draft: TodayVisitDraft
    @Environment(\.scenePhase) private var phase
    @State private var plan: PlayGoals?
    @State private var watches: [PriceWatch] = []

    private struct Refresh: Equatable {
        let phase: ScenePhase
        let reading: Int
        let market: Date?
    }

    var body: some View {
        let now = Date.now
        let activePlan = currentToday ? draft.lastPlan ?? plan : plan
        let activeDraft = currentToday && draft.scope != nil || draft.scope == scope
        let minutes = activeDraft ? Int(draft.minutes) ?? activePlan?.minutes : activePlan?.minutes
        let agenda = visitAgenda(activePlan, at: now)
        let deadlines = market?.priceChanges(minutes: minutes, agenda: agenda) ?? []
        let nextDay = Calendar.current.dateInterval(of: .day, for: now)?.end
        let updates = (deadlines + [nextDay].compactMap { $0 }).filter { $0 > now }.sorted()
        TimelineView(.explicit([now] + updates)) { clock in
            let current = visitAgenda(activePlan, at: clock.date)
            if let market, let current,
               let watch = (currentToday ? activePlan?.watches ?? [] : watches).first(where: { $0.evaluate(market, at: clock.date).reached }),
               let reason = market.watchLead(at: clock.date, minutes: minutes, agenda: current, watches: [watch], names: gameNames) {
                let crop = gameNames.playerMarket(watch.itemID, fallback: watch.name)
                cue(title: String(localized: "Price target met · \(crop)"), detail: reason,
                    action: String(localized: "Check bids"), symbol: "tag", open: openMarket)
            } else if let goal = current?.selected.first {
                cue(title: gameNames.playerGoal(goal), detail: goal.minutes.map { String(localized: "\($0) min in your plan") },
                    action: currentToday ? String(localized: "See this step") : String(localized: "Open Today"),
                    symbol: "sun.max", open: openToday)
            } else if activePlan != nil {
                cue(title: String(localized: "Plan your visit"), detail: nil,
                    action: String(localized: "Open Today"), symbol: "sun.max", open: openToday)
            }
        }
        .task(id: Refresh(phase: phase, reading: readingRevision, market: market?.observedAt)) {
            guard phase == .active else { return }
            let saved = try? await PlayGoalJournal.device.read(scope)
            let personal = try? await PlayGoalJournal.device.read(.personal)
            guard !Task.isCancelled else { return }
            plan = saved
            watches = personal?.watches ?? []
        }
    }

    private func visitAgenda(_ plan: PlayGoals?, at date: Date) -> PlayAgenda? {
        guard let plan else { return nil }
        return currentToday && draft.scope != nil || draft.scope == scope
            ? draft.agenda(for: plan, at: date) : plan.agenda(on: date)
    }

    private func cue(title: String, detail: String?, action: String, symbol: String,
                     open: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(.title3, design: .rounded, weight: .bold))
            if let detail { Text(detail).font(.subheadline) }
            Button(action: open) {
                OrbitHomeAction(title: action, symbol: symbol, prominent: prominent)
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.white.opacity(0.13), in: RoundedRectangle(cornerRadius: 18))
    }
}

/// Turn the planet sideways or pull it down. An upward swipe belongs to the page around it.
private struct PlanetDrag: ViewModifier {
    let touch: GestureState<CGSize>
    @Binding var pan: CGSize
    let pullsDown: Bool
    let finished: (CGSize) -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            // Since iOS 18 a SwiftUI drag holds the list still, even as a simultaneous gesture.
            content.gesture(PlanetPan(pullsDown: pullsDown) { pan = $0 } finished: { finished($0) })
        } else {
            content.simultaneousGesture(DragGesture(minimumDistance: 14)
                .updating(touch) { value, state, _ in state = value.translation }
                .onEnded { finished($0.translation) })
        }
    }
}

@available(iOS 18, *)
private struct PlanetPan: UIGestureRecognizerRepresentable {
    let pullsDown: Bool
    let moved: (CGSize) -> Void
    let finished: (CGSize) -> Void

    init(pullsDown: Bool, moved: @escaping (CGSize) -> Void, finished: @escaping (CGSize) -> Void) {
        self.pullsDown = pullsDown
        self.moved = moved
        self.finished = finished
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator(pullsDown: pullsDown) }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.maximumNumberOfTouches = 1
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.pullsDown = pullsDown
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let translation = recognizer.translation(in: recognizer.view)
        let movement = CGSize(width: translation.x, height: translation.y)
        switch recognizer.state {
        case .began, .changed: moved(movement)
        case .ended:
            moved(.zero)
            finished(movement)
        case .cancelled, .failed: moved(.zero)
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var pullsDown: Bool

        init(pullsDown: Bool) { self.pullsDown = pullsDown }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let recognizer = recognizer as? UIPanGestureRecognizer else { return true }
            let speed = recognizer.velocity(in: recognizer.view)
            if abs(speed.x) > abs(speed.y) { return true }
            return pullsDown && speed.y > 0 && pageIsAtTop(around: recognizer.view)
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        /// Farther down the page, a downward swipe scrolls back up instead of asking Sprout.
        private func pageIsAtTop(around view: UIView?) -> Bool {
            var parent = view
            while let current = parent {
                if let page = current as? UIScrollView {
                    return page.contentOffset.y <= 1 - page.adjustedContentInset.top
                }
                parent = current.superview
            }
            return true
        }
    }
}

/// The night behind the planet, with its stars.
struct OrbitCoverSky: View {
    let firstEvening: Bool
    var starsOnly = false

    var body: some View {
        TimelineView(.everyMinute) { clock in
            let late = OrbitPalette.usesLateSky(at: clock.date, firstEvening: firstEvening)
            let atmosphere = late ? Color(red: 0.47, green: 0.59, blue: 1).opacity(0.2)
                : Color(red: 0.50, green: 0.36, blue: 0.57).opacity(0.6)
            if starsOnly {
                Color.clear
            } else {
                (late ? OrbitPalette.lateSky : OrbitPalette.sky)
                    .overlay {
                        RadialGradient(colors: [atmosphere, .clear], center: late ? .topTrailing : .topLeading,
                                       startRadius: 0, endRadius: 240)
                    }
            }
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
}

/// Cuts a page off above the room buttons. Its other sides reach the edges of the screen.
struct ClippedBelow: Shape {
    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX - 1000, y: rect.minY - 1000, width: rect.width + 2000, height: rect.height + 1000))
    }
}

/// Offers its content the height of the opening page. A list row alone would let the content take any height.
private struct OpeningFit: Layout {
    let height: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        guard let height else { return content.sizeThatFits(proposal) }
        let size = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: max(0, height)))
        return CGSize(width: size.width, height: max(height, size.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

/// How the first visit fits a short cover, as on an open iPhone Duo, with every button in view.
enum OrbitFirstVisitShape {
    /// The greeting and planet stand beside the card.
    case besideCard
    /// The greeting shares a row with the planet above the card.
    case aboveCard
}

/// An illustrated opening to the real journal. Its places are remembered names, not game-map coordinates.
struct OrbitHomeCover<Status: View, Actions: View>: View {
    let initial: FirstMoveView.Planet?
    let files: DeviceJournal
    let cards: DeviceJournal
    @Binding var bearing: Double
    let loading: Bool
    let readingRevision: Int
    var firstEvening = false
    var landscapeHeight: CGFloat = 246
    var landscapeBesideActions = false
    var compactFirstVisit: OrbitFirstVisitShape?
    var openingHeight: CGFloat?
    var planetCoordinateSpace: Namespace.ID?
    var hidesPlanetArtwork = false
    var planetFrameChanged: (CGRect) -> Void = { _ in }
    var showVisitCue = false
    var integratedSky = false
    var currentToday = false
    var prominentVisitCue = true
    let openToday: () -> Void
    let openMarket: () -> Void
    @ObservedObject var visitDraft: TodayVisitDraft
    var pullToAsk: (() -> Void)?
    let openPlace: (PlayGoalScope, String, String) -> Void
    @ViewBuilder let sourceStatus: () -> Status
    @ViewBuilder let actions: () -> Actions
    private struct ReadingSelection: Hashable {
        let planet: FirstMoveView.Planet?
        let revision: Int
    }
    private struct MarketSelection: Equatable {
        let revision: Int
        let observedAt: Date?
    }

    @State private var scope = PlayGoalScope.personal
    @State private var displayedPlanet: FirstMoveView.Planet?
    @State private var reading: PlanetReading?
    @State private var loadedLandmarks: [JournalLandmark] = []
    @State private var market: HomeShopReading?
    @ObservedObject private var foregroundMarket = ForegroundMarket.shared
    /// The finger's path across the planet on systems before iOS 18.
    @GestureState private var touch = CGSize.zero
    @State private var pan = CGSize.zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let sproutPullThreshold: CGFloat = 98

    private var movement: CGSize { pan == .zero ? touch : pan }
    private var sproutPull: CGFloat {
        pullToAsk != nil && movement.height > abs(movement.width) ? movement.height : 0
    }

    private func turned(by movement: CGSize, diameter: CGFloat) -> Double {
        abs(movement.width) > abs(movement.height) ? Double(movement.width / max(100, diameter)) * .pi : 0
    }

    private func finishDrag(_ movement: CGSize, diameter: CGFloat) {
        if abs(movement.width) > abs(movement.height) {
            withAnimation(reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.78)) {
                bearing += turned(by: movement, diameter: diameter)
            }
        } else if movement.height >= sproutPullThreshold {
            pullToAsk?()
        }
    }

    private var currentReading: PlanetReading? { displayedPlanet == initial ? reading : nil }
    private var landmarks: [JournalLandmark] { displayedPlanet == initial ? loadedLandmarks : [] }
    private var name: String { currentReading?.planetName ?? (initial.map { "Planet \($0.role.uid)" } ?? "Dear Little Planet") }

    var body: some View {
        Group {
            if compactFirstVisit == .besideCard {
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 8) {
                        greeting
                        planet
                    }
                    .frame(maxWidth: .infinity)
                    actions().frame(maxWidth: .infinity)
                }
            } else if compactFirstVisit == .aboveCard {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        greetingWords
                        planet
                    }
                    sourceStatus()
                    actions()
                }
            } else if landscapeBesideActions {
                HStack(spacing: 20) {
                    landscape.frame(maxWidth: .infinity)
                    VStack(spacing: 16) {
                        greeting
                        visitCue
                        actions()
                    }
                    .frame(maxWidth: .infinity)
                }
            } else {
                OpeningFit(height: openingHeight.map { $0 - 40 }) {
                    VStack(spacing: 12) {
                        greeting.fixedSize(horizontal: false, vertical: true)
                        landscape.layoutPriority(1)
                        if openingHeight != nil { Spacer(minLength: 0) }
                        visitCue.fixedSize(horizontal: false, vertical: true)
                        actions().fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(integratedSky ? 8 : 20)
        .frame(minHeight: openingHeight, alignment: .top)
        .foregroundStyle(.white)
        .background {
            // The opening page draws its sky across the whole screen.
            if openingHeight == nil { OrbitCoverSky(firstEvening: firstEvening, starsOnly: integratedSky) }
        }
        .clipShape(RoundedRectangle(cornerRadius: integratedSky || openingHeight != nil ? 0 : 32, style: .continuous))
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
            guard !Task.isCancelled else { return }
            if scope != chosenScope { loadedLandmarks = [] }
            scope = chosenScope
            displayedPlanet = initial
            reading = chosenReading
            let selectedPlaces = (try? await MemoryBook.device.landmarks(in: chosenScope)) ?? []
            guard !Task.isCancelled else { return }
            loadedLandmarks = selectedPlaces
        }
        .task(id: MarketSelection(revision: readingRevision, observedAt: foregroundMarket.saved?.observedAt)) {
            let display = try? await HomeShopJournal.appDisplay.read()
            guard !Task.isCancelled else { return }
            market = display
        }
    }

    @ViewBuilder private var visitCue: some View {
        if showVisitCue, let initial, currentReading?.role == initial.role {
            OrbitVisitCue(scope: scope, readingRevision: readingRevision, market: market, prominent: prominentVisitCue,
                          openToday: openToday, openMarket: openMarket, currentToday: currentToday, draft: visitDraft)
                .id(scope)
        }
    }

    private var greeting: some View {
        VStack(alignment: integratedSky ? .leading : .center, spacing: 4) {
            greetingWords
            sourceStatus()
        }
        .frame(maxWidth: .infinity, alignment: integratedSky ? .leading : .center)
    }

    private var greetingWords: some View {
        VStack(alignment: integratedSky ? .leading : .center, spacing: 4) {
            Text(firstEvening ? String(localized: "Dear little planet,") :
                 currentReading?.planetName.map { String(localized: "Dear \($0),") } ?? name)
                .font(.system(.largeTitle, design: .serif, weight: .semibold))
                .multilineTextAlignment(integratedSky ? .leading : .center)
                .accessibilityIdentifier("orbit-planet-name")
            if firstEvening {
                Text("Every little world has a story.")
                    .font(.system(.subheadline, design: .serif).italic())
                    .multilineTextAlignment(integratedSky ? .leading : .center)
                    .foregroundStyle(.white.opacity(0.85))
            } else if let reading = currentReading {
                let date = reading.observedAt.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(PlayerLanguage.locale))
                Text("\(reading.source) · \(date)")
                    .font(.footnote).foregroundStyle(.white.opacity(0.85))
            } else if !loading && displayedPlanet == initial {
                Text(initial == nil ? String(localized: "Personal journal") : String(localized: "No saved reading available"))
                    .font(.subheadline).foregroundStyle(.white.opacity(0.85))
            }
        }
        .frame(maxWidth: .infinity, alignment: integratedSky ? .leading : .center)
    }

    private var landscape: some View {
        VStack(spacing: 12) {
            planet
            if integratedSky && currentToday {
                TimelineView(.everyMinute) { clock in
                    Text("now · \(clock.date.formatted(.dateTime.hour().minute().locale(PlayerLanguage.locale)))")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        .background(.black.opacity(0.20), in: Capsule())
                }
            }
            if !landmarks.isEmpty {
                HStack(spacing: 16) {
                    Button { turn(1) } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Turn journal places left")
                    Text("Places from your journal").font(.caption)
                        // The planet makes room, not these words.
                        .fixedSize(horizontal: false, vertical: true)
                    Button { turn(-1) } label: {
                        Image(systemName: "arrow.clockwise")
                            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Turn journal places right")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white.opacity(0.9))
            }
        }
    }

    private var planet: some View {
        GeometryReader { geometry in
            let diameter = max(0, min(geometry.size.width * 0.76, geometry.size.height * 0.93))
            let center = CGPoint(x: geometry.size.width / 2, y: geometry.size.height / 2)
            let drag = turned(by: movement, diameter: diameter)
            ZStack {
                orbitRing(diameter: diameter, front: false)
                    .position(center)
                OrbitLandscape(rotation: bearing + drag, shade: firstEvening ? 1 : 0)
                    .opacity(hidesPlanetArtwork ? 0 : 1)
                    .animation(nil, value: hidesPlanetArtwork)
                    .frame(width: diameter * 1.22, height: diameter * 1.22)
                    .onGeometryChange(for: CGRect?.self, of: { [planetCoordinateSpace] proxy in
                        planetCoordinateSpace.map { proxy.frame(in: .named($0)) }
                    }) { frame in
                        if let frame { planetFrameChanged(frame) }
                    }
                    .position(center)
                    .accessibilityHidden(true)
                orbitRing(diameter: diameter, front: true)
                    .position(center)
                let visible = visiblePlaces(diameter: diameter)
                ForEach(visible, id: \.landmark.id) { pin in
                    Button { openPlace(scope, name, pin.landmark.name) } label: {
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
            .offset(y: reduceMotion ? 0 : min(sproutPull * 0.45, 70))
            .frame(width: geometry.size.width, height: geometry.size.height)
            .overlay(alignment: .top) {
                if sproutPull >= sproutPullThreshold {
                    Text("Release to ask Sprout")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(.regularMaterial, in: Capsule())
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
            .modifier(PlanetDrag(touch: $touch, pan: $pan, pullsDown: pullToAsk != nil) {
                finishDrag($0, diameter: diameter)
            })
            .overlay {
                if showVisitCue, !firstEvening, let market, !market.bids.isEmpty, let end = market.endsAt {
                    OrbitMarketRing(observedAt: market.observedAt, deadline: end, diameter: diameter,
                                    center: center, tilt: ringTilt(diameter: diameter), openMarket: openMarket)
                        .id(end)
                }
            }
        }
        // On a short screen the planet makes room for the buttons below it.
        .frame(minHeight: openingHeight == nil ? landscapeHeight : 100, idealHeight: landscapeHeight, maxHeight: landscapeHeight)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Planet illustration")
        .accessibilityIdentifier("orbit-planet-illustration")
    }

    private func orbitRing(diameter: CGFloat, front: Bool) -> some View {
        let ring = Ellipse().stroke(Color(red: 1, green: 0.83, blue: 0.50).opacity(front ? 0.92 : 0.55),
                                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: firstEvening ? [2, 6] : []))
            .frame(width: diameter * 1.28, height: diameter * 0.42)
        return ring
            .mask(alignment: front ? .bottom : .top) {
                Rectangle().frame(height: diameter * 0.21 + 1)
            }
            .rotationEffect(.radians(ringTilt(diameter: diameter)))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func ringTilt(diameter: CGFloat) -> Double {
        (-19 + (reduceMotion ? 0 : sin(bearing + turned(by: movement, diameter: diameter)) * 8)) * .pi / 180
    }

    private struct PlacePin {
        let landmark: JournalLandmark
        let x: CGFloat
        let y: CGFloat
    }

    private func visiblePlaces(diameter: CGFloat) -> [PlacePin] {
        guard !landmarks.isEmpty else { return [] }
        var visible: [PlacePin] = []
        let drag = turned(by: movement, diameter: diameter)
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

/// A saved market deadline moves around the front arc as the player looks ahead.
private struct OrbitMarketRing: View {
    let observedAt: Date
    let deadline: Date
    let diameter: CGFloat
    let center: CGPoint
    let tilt: Double
    let openMarket: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState(resetTransaction: Transaction(animation: .easeOut(duration: 0.42)))
    private var dragMinutes: Double = 0
    @State private var accessibleMinutes: Double = 0
    private let horizon = 180.0

    var body: some View {
        TimelineView(.everyMinute) { clock in
            let now = max(clock.date, Date.now)
            let minutesUntilDeadline = deadline.timeIntervalSince(now) / 60
            if observedAt <= now, minutesUntilDeadline > 0, minutesUntilDeadline <= horizon {
                let offset = max(dragMinutes, accessibleMinutes)
                let preview = now.addingTimeInterval(offset * 60)
                let time = deadline.formatted(date: .omitted, time: .shortened)
                let detail = offset == 0 ? String(localized: "Home bids end at \(time)", locale: PlayerLanguage.locale)
                    : preview >= deadline ? String(localized: "Saved home bids would have ended")
                    : String(localized: "Home bids are due to end at \(time)", locale: PlayerLanguage.locale)
                ZStack(alignment: .bottom) {
                    VStack(spacing: 2) {
                        if offset > 0 {
                            Text("Looking ahead · \(preview.formatted(date: .omitted, time: .shortened))")
                                .font(.caption.weight(.semibold))
                        }
                        Text(offset == 0 ? String(localized: "Starmigo · \(detail)") : detail).font(.caption2)
                    }
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(.regularMaterial, in: Capsule())
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
                    marker(detail: detail, offset: offset)
                        .position(point(for: minutesUntilDeadline - offset))
                }
            }
        }
        .transaction { if reduceMotion { $0.animation = nil } }
    }

    private func marker(detail: String, offset: Double) -> some View {
        Button(action: openMarket) {
            Text(deadline.formatted(date: .omitted, time: .shortened))
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(OrbitPalette.honeyInk)
                .frame(minWidth: 42, minHeight: 42)
                .background(OrbitPalette.honey, in: Circle())
                .frame(width: 48, height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Starmigo home bid deadline")
        .accessibilityIdentifier("orbit-market-deadline")
        .accessibilityValue(offset == 0 ? detail : String(localized: "Looking ahead \(Int(offset)) minutes. \(detail)", locale: PlayerLanguage.locale))
        .accessibilityHint("Open Market to check the saved bids.")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: accessibleMinutes = min(horizon, accessibleMinutes + 15)
            case .decrement: accessibleMinutes = max(0, accessibleMinutes - 15)
            @unknown default: break
            }
        }
        .accessibilityAction(named: Text("Return to now")) { accessibleMinutes = 0 }
        // A scrub must consume its gesture before the button can open Market.
        .highPriorityGesture(DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .updating($dragMinutes) { drag, minutes, transaction in
                transaction.animation = nil
                if abs(drag.translation.width) > abs(drag.translation.height) {
                    minutes = min(horizon, max(0, -Double(drag.translation.width) / 0.7))
                }
            })
    }

    private func point(for remainingMinutes: Double) -> CGPoint {
        let angle = max(-1, min(1, remainingMinutes / horizon)) * 1.25
        let x = diameter * 0.64 * CGFloat(sin(angle))
        let y = diameter * 0.21 * CGFloat(cos(angle))
        return CGPoint(x: center.x + x * CGFloat(cos(tilt)) - y * CGFloat(sin(tilt)),
                       y: center.y + x * CGFloat(sin(tilt)) + y * CGFloat(cos(tilt)))
    }
}

/// Original cover artwork. Turning the orbit moves remembered places, rather than claiming to map game terrain.
struct OrbitLandscape: View {
    let rotation: Double
    var shade: Double = 0
    var shadowRadius: CGFloat = 20
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image("OrbitWorld")
            .resizable()
            .scaledToFit()
            .rotation3DEffect(.degrees(reduceMotion ? 0 : sin(rotation) * 7), axis: (x: 0, y: 1, z: 0))
            .saturation(1 - 0.65 * shade)
            .colorMultiply(Color(red: 1 - 0.40 * shade, green: 1 - 0.35 * shade, blue: 1 - 0.14 * shade))
            .shadow(color: Color(red: 0.14, green: 0.57, blue: 0.53).opacity(0.4), radius: shadowRadius)
    }
}
