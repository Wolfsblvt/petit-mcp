import AppIntents
import Combine
import CoreSpotlight
import SwiftUI

extension PlanetReading {
    static func displayCounterLabel(_ key: String) -> String {
        let prefix = "omnidex.categories."
        guard AdviceLanguage.player.usesLocalizedProse, key.hasPrefix(prefix),
              let separator = key.lastIndex(of: ".") else { return displayedCounter(key) }
        let start = key.index(key.startIndex, offsetBy: prefix.count)
        guard start < separator else { return displayedCounter(key) }
        let category = CollectionVisit.displayCategory(String(key[start..<separator]))
        switch key[key.index(after: separator)...] {
        case "collected": return String(localized: "Omnidex · \(category) · Collected")
        case "total": return String(localized: "Omnidex · \(category) · Total")
        default: return displayedCounter(key)
        }
    }

    private static func displayedCounter(_ key: String) -> String {
        AdviceLanguage.player.usesLocalizedProse ? playerCounterLabel(key) : counterLabel(key)
    }
}
import UIKit
import UniformTypeIdentifiers
import PlanetCore
import PlanetTools
import WebKit

private struct OutingLink: View {
    let files: DeviceJournal
    let cards: DeviceJournal
    let planets: [FirstMoveView.Planet]
    let initial: FirstMoveView.Planet?
    let busy: Bool

    var body: some View {
        RoomLink("Take me somewhere") {
            JournalOutingView(files: files, cards: cards, planets: planets, planet: initial)
        }
        .disabled(busy)
    }
}

/// The Almanac's rows. They are a view of their own so that the list around them has a short type.
private struct AlmanacLinks: View {
    let files: DeviceJournal
    let cards: DeviceJournal
    let planets: [FirstMoveView.Planet]
    let initial: FirstMoveView.Planet?
    let busy: Bool
    let includeOuting: Bool
    let openOverview: () -> Void

    var body: some View {
        Section {
            Button("Your planet", action: openOverview)
            // People come here with a question. The pages that answer most of them stand before the long list.
            RoomLink("Game guides") { GameGuidesView() }
            RoomLink("Quick gifts") { EasyGiftGuideView() }
            RoomLink("What can I catch?") {
                CatchGuideView(journal: .device, scope: .personal, sample: false)
            }
            NormalSellPriceLink(bags: NormalSellPriceBags(planets: planets, files: files, cards: cards))
            RoomLink("What does the next house cost?") {
                HouseGuideView(planets: planets, initial: initial, files: files, cards: cards)
            }
            .accessibilityIdentifier("open-house-guide")
        }
        TonightLinks(context: TonightContext())
        GuideSection("Cook and give") {
            RoomLink("Recipe guide") { RecipeGuideView() }
            RoomLink("Neighbor gift guide") { NeighborGuideView() }
            RoomLink("Who would like this?") {
                GiftFinderView(journal: .device, scope: .personal, sample: false, readings: [])
            }
        }
        GuideSection("Plans") {
            RoomLink("My play plan") { PlayPlanView(journal: .device, scope: .personal) }
            if includeOuting { OutingLink(files: files, cards: cards, planets: planets, initial: initial, busy: busy) }
        }
        GuideSection("Grow") {
            RoomLink("What should I plant?") {
                PlantingView(journal: .device, scope: .personal, sample: false)
            }
            RoomLink("Crop care") {
                CropCareView(journal: .device, scope: .personal, sample: false)
            }
            RoomLink("Luca Arbor guide") { ArborView(readings: [], role: nil) }
        }
        GuideSection("This season") {
            RoomLink("Game calendar") { GameEventCalendarView() }
            RoomLink("Seasons and crop calendar") { GameCalendarView() }
            RoomLink("Resident birthdays") { PublicBirthdaysView() }
            RoomLink("Reminders") { CalendarRemindersView() }
            RoomLink("Redeem codes") { RedeemCodesView() }
            RoomLink("Season of Snowfall") {
                SnowfallView(journal: .device, scope: .personal, sample: false)
            }
            RoomLink("Daily tasks") {
                DailyGuideView(journal: .device, scope: .personal, sample: false)
            }
            RoomLink("Web check-in rewards") { WebCheckInView() }
        }
        GuideSection("Collect") {
            RoomLink("What did I see?") { CreatureSightingView(journal: .device, scope: .personal) }
            RoomLink("Omnidex rewards") {
                RewardVisit(readings: [], journal: .device, scope: .personal, sample: false)
            }
        }
        GuideSection("Shop and make") {
            RoomLink("Where do I buy it?") { ShopGuideView(journal: .device, scope: .personal) }
            RoomLink("Make it mine") { MakeItMineView(journal: .device, scope: .personal) }
        }
        GuideSection("Look it up") {
            RoomLink("Memos and unlocks") {
                MemoGuideView(journal: .device, scope: .personal, sample: false)
            }
        }
    }
}

struct PlanetJournalView: View {
    // This is the standalone copy of the app icon, not a named image set.
    private static let sprout = Bundle.main.url(forResource: "universal-1024x1024", withExtension: "png")
        .flatMap { UIImage(contentsOfFile: $0.path) }
    private static let sproutMarkOnDark = UIImage(named: "on-dark-2048x1581")

    @AppStorage(SproutEntry.preferenceKey) private var sproutEntry = SproutEntry.device
    @AppStorage(GameLanguage.preferenceKey) private var gameLanguageOverride: String?
    @AppStorage("preferOfflineTabletVisit") private var preferOfflineTabletVisit = false
    @State private var journal = DeviceJournal(.files)
    private let cardJournal = DeviceJournal.connectedCards
    @State private var savedCards: [PlanetReading.Role] = []
    @State private var recentPlanet: FirstMoveView.Planet?
    @State private var showingCard = false
    @State private var showingPlanetOverview = false
    @State private var planetOverviewInBook: Bool?
    @State private var canShowPlanetOverviewInBook = false
    @State private var overviewPage: PlanetOverviewPage = .readings
    @State private var managingData = false
    @State private var showingReadingSettings = false
    @State private var showingOrbitReadingStatus = false
    @State private var showingOrbitReadingSettings = false
    @State private var managingCompanion = false
    @State private var confirmingSignOut = false
    private enum WebsiteReset { case idle, clearing, cleared }
    @State private var websiteReset = WebsiteReset.idle
    private var clearingSignIn: Bool { websiteReset == .clearing }
    @State private var roles: [PlanetReading.Role] = []
    @State private var loading = true
    @State private var importing = false
    @State private var choosingFile = false
    @StateObject private var sharedFiles = SharedFilePresenter()
    @State private var errorMessage: String?
    @ObservedObject private var requests = JournalRequest.shared
    @State private var atHome = false
    @State private var destination: JournalRequest.Destination?
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(BackgroundReadings.openingCardKey) private var allowOpeningCard = false
    @AppStorage(BackgroundReadings.foregroundCardChoiceKey) private var foregroundCardChoice: Bool?
    @AppStorage(HomeShopJournal.deviceRefreshGrantKey) private var marketGrant: String?
    @ObservedObject private var foregroundMarket = ForegroundMarket.shared
    @State private var batches: [SharedScreenshots.Batch] = []
    @State private var sharedPicturesUnavailable = false
    @State private var removing: SharedScreenshots.Batch?
    @State private var orbitBearing = 0.0
    @State private var orbitReadingRevision = 0
    @State private var writingFirstPage = false
    private struct CardReceipt {
        let reading: PlanetReading
        let canUndo: Bool
        let previousPlanet: FirstMoveView.Planet?
    }
    @State private var cardReceipt: CardReceipt?
    @State private var undoingCard = false
    @State private var tookBackCard = false
    private enum OrbitDestination {
        case sample
        case sprout(planet: FirstMoveView.Planet? = nil, focusDraft: Bool)
        case reading(FirstMoveView.Planet)
        case readingStatus
        case about
        case sharedScreenshots
        case place(PlayGoalScope, String, String)
    }
    @State private var orbitDestination: OrbitDestination?
    @State private var bookRoom: BookRoom = .today
    @StateObject private var todayDraft = TodayVisitDraft()
    @State private var bookRoomWasOpened = false
    @State private var wideBookWindow: Bool?
    private enum BookScreenshotReview {
        case inbox
        case picture(scope: PlayGoalScope, name: String, place: String?)
        case shared(SharedScreenshots.Batch, FirstMoveView.Planet?, returnToInbox: Bool)
    }
    @State private var bookScreenshotReview: BookScreenshotReview?
    @State private var bookPageFrame: CGRect?
    @Namespace private var journalWindowSpace
    @State private var phoneRoom: BookRoom?
    @State private var phoneJournalQuery = ""
    @State private var typingInSheet = false
    /// The iPad and the unfolded phone show the book beside or below Orbit instead of one compact room.
    @State private var showsWideBook = false
    /// The room a swipe started from. Its bars stay until the swipe settles, because a bar that
    /// appears under the finger resizes the pages and carries the same swipe one room too far.
    @State private var swipedFrom: BookRoom?
    @Namespace private var phonePlanetGeometry
    @State private var phoneOrbitFrame: CGRect?
    @State private var phonePlanetFlight: PhonePlanetFlight?
    private struct PhonePlanetFlight {
        let id = UUID()
        let orbit: CGRect
    }
    private var phoneDockHeight: CGFloat { dynamicTypeSize.isAccessibilitySize ? 64 : 48 }
    private let phoneDockInset: CGFloat = 16
    private let phoneDockPlanetTarget: CGFloat = 48
    private let phoneDockPlanetSize: CGFloat = 40
    private let phoneTodayOpenDistance: CGFloat = 72
    @GestureState private var todayPull: CGFloat = 0
    @GestureState private var todayClosePull: CGFloat = 0

    private enum PlanetOverviewPage: Hashable {
        case readings, devicePlan, journal, shop, copies, sprout, readingStatus, homeScreen, about
    }

    private enum BookRoom: String, CaseIterable, Identifiable {
        case today = "Today", journal = "Journal", market = "Market", almanac = "Almanac"
        var id: Self { self }
        var title: String {
            switch self {
            case .today: String(localized: "Today")
            case .journal: String(localized: "Journal")
            case .market: String(localized: "Market")
            case .almanac: String(localized: "Almanac")
            }
        }
        var navigationTitle: String {
            switch self {
            case .today, .almanac: title
            case .journal: String(localized: "My journal")
            case .market: String(localized: "Home crop bids")
            }
        }
        var shortcut: KeyEquivalent {
            switch self {
            case .today: "1"
            case .journal: "2"
            case .market: "3"
            case .almanac: "4"
            }
        }
        var symbol: String {
            switch self {
            case .today: "sun.max"
            case .journal: "book.closed"
            case .market: "tag"
            case .almanac: "sparkle"
            }
        }
    }

    private var activeMarketGrant: String? {
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["JOURNAL_TEST_DIRECT_BACKGROUND_READINGS"] != nil { return nil }
        #endif
        guard phase == .active, !clearingSignIn, !foregroundMarket.reviewing else { return nil }
        return marketGrant
    }

    private var activeCardRole: PlanetReading.Role? {
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["JOURNAL_TEST_DIRECT_BACKGROUND_READINGS"] != nil { return nil }
        #endif
        guard allowOpeningCard, phase == .active, !loading, !showingCard, !managingData, !clearingSignIn else { return nil }
        if let recentPlanet, recentPlanet.origin == .planetCard, savedCards.contains(recentPlanet.role) {
            return recentPlanet.role
        }
        return savedCards.count == 1 ? savedCards.first : nil
    }

    private var readyRequest: JournalRequest.Destination? {
        guard atHome, !loading, !choosingFile, !importing, !showingCard, !managingData, !showingReadingSettings, !confirmingSignOut,
              !managingCompanion, !showingPlanetOverview, !clearingSignIn, !writingFirstPage, errorMessage == nil,
              destination == nil, orbitDestination == nil, bookScreenshotReview == nil
        else { return nil }
        return requests.pending
    }

    var body: some View {
        let planets = savedCards.map { FirstMoveView.Planet(origin: .planetCard, role: $0) }
            + roles.map { FirstMoveView.Planet(origin: .files, role: $0) }
        let initial = planets.count == 1 ? planets.first : planets.first { $0 == recentPlanet }
        let marketScreenshots = ScreenshotButton(planets: planets, files: journal, cards: cardJournal)
        NavigationStack {
            GeometryReader { geometry in
                // iPad keeps one room stack in a small window as well as at full size.
                let showsBook = UIDevice.current.userInterfaceIdiom == .pad || geometry.size.width >= 600
                let cardInBook = geometry.size.width >= 700 && !dynamicTypeSize.isAccessibilitySize
                let todayRoot = showsBook
                    ? bookRoom == .today && !showingCard && !showingPlanetOverview
                    : (swipedFrom ?? phoneRoom) == .today && phoneRoom != nil
                ZStack {
                    if showsBook {
                        tabletBook(size: geometry.size, cardInBook: cardInBook, planets: planets,
                                   initial: initial, marketScreenshots: marketScreenshots)
                            .sealed()
                            .disabled(bookScreenshotReview != nil)
                            .allowsHitTesting(bookScreenshotReview == nil)
                    } else {
                        compactOpening(planets: planets, initial: initial)
                            .sealed()
                            // On a short screen the keyboard of a sheet can squeeze the book behind it to nothing.
                            // The pager then falls back to Today, and a page saved in the journal does not open.
                            .ignoresSafeArea(typingInSheet ? .keyboard : [], edges: .bottom)
                            .onReceive(Self.typingBegan) { typingInSheet = Self.isInSheet($0.object as? UIView) }
                            .disabled(bookScreenshotReview != nil)
                            .accessibilityHidden(bookScreenshotReview != nil)
                            .allowsHitTesting(bookScreenshotReview == nil)
                    }
                    if let review = bookScreenshotReview {
                        // The book and Orbit can change layout without replacing this editor or its selected picture.
                        let frame = (showsBook ? bookPageFrame : nil) ?? CGRect(origin: .zero, size: geometry.size)
                        screenshotReview(review, planets: planets)
                            .sealed()
                            .frame(width: frame.width, height: frame.height)
                            .background {
                                if !showsBook { OrbitPalette.night }
                            }
                            .position(x: frame.midX, y: frame.midY)
                            .environment(\.colorScheme, .dark)
                    }
                }
                .background { if todayRoot { OrbitPalette.sky.ignoresSafeArea() } }
                .toolbar(bookScreenshotReview != nil || todayRoot ? .hidden : .automatic, for: .navigationBar)
                .coordinateSpace(name: journalWindowSpace)
                .sheet(isPresented: Binding(get: { showingCard && !cardInBook }, set: { showingCard = $0 })) {
                    planetCard(inBook: false).sealed()
                }
                .sheet(isPresented: Binding(get: {
                    showingPlanetOverview && !(planetOverviewInBook ?? cardInBook)
                }, set: { showingPlanetOverview = $0 })) {
                    planetOverview(planets: planets, initial: initial, inBook: false).sealed()
                }
                .onChange(of: showsBook) { showsBook in
                    if showsBook {
                        bookRoomWasOpened = phoneRoom != nil
                        if let phoneRoom {
                            bookRoom = phoneRoom
                            self.phoneRoom = nil
                        }
                    } else if bookRoomWasOpened {
                        phoneRoom = bookRoom
                    }
                }
            }
            .sealed()
            .background {
                // Measure the window behind the keyboard. The book still lays out its
                // contents in the smaller usable space while the player is typing.
                Color.clear
                    .onGeometryChange(for: Bool.self, of: { Self.prefersWideBook($0.size) }) {
                        wideBookWindow = $0
                    }
                    .ignoresSafeArea(.keyboard, edges: .bottom)
            }
            .onGeometryChange(for: Bool.self, of: { $0.size.width >= 700 }) {
                if UIDevice.current.userInterfaceIdiom == .pad { canShowPlanetOverviewInBook = $0 }
            }
            .onGeometryChange(for: Bool.self, of: { $0.size.width >= 600 }) {
                showsWideBook = $0 || UIDevice.current.userInterfaceIdiom == .pad
            }
            .navigationTitle(phoneRoom?.navigationTitle ?? String(localized: "Your planet"))
            .navigationBarTitleDisplayMode(.inline)
            // Options lives in this bar. A bar that emptied on the opening list also stayed empty in the next room.
            .barStays()
            .toolbarBackground(OrbitPalette.night, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .onAppear {
                atHome = true
                orbitReadingRevision += 1
                reloadPictures()
            }
            .navigationDestination(isPresented: Binding(get: { destination != nil }, set: {
                if !$0 { destination = nil }
            })) {
                destinationPage(planets: planets, initial: initial, marketScreenshots: marketScreenshots).sealed()
            }
            .navigationDestination(isPresented: Binding(get: { orbitDestination != nil }, set: {
                if !$0 { orbitDestination = nil }
            })) {
                orbitPage(planets: planets).sealed()
            }
            .safeAreaInset(edge: .bottom) {
                websiteResetNotice
            }
            .sealed()
            .onDisappear {
                atHome = false
                if websiteReset == .cleared { websiteReset = .idle }
            }
            .sheet(isPresented: $writingFirstPage) {
                WriteMemoryPage(scope: .personal, name: String(localized: "Personal journal")) { _ in
                    orbitReadingRevision += 1
                }
            }
            .toolbar {
                if bookScreenshotReview == nil {
                    journalToolbar(planets: planets)
                }
            }
            .confirmationDialog("Clear Planet Card and Starmigo sign-ins on this device?", isPresented: $confirmingSignOut) {
                Button("Clear sign-in", role: .destructive) {
                    websiteReset = .clearing
                    PlanetCardBrowser.beginClearingSession()
                    ForegroundMarket.shared.beginClearingSession()
                    Task { @MainActor in
                        defer {
                            PlanetCardBrowser.finishClearingSession()
                            ForegroundMarket.shared.finishClearingSession()
                        }
                        BackgroundReadings.changePermission(false, for: BackgroundReadings.enabledKey)
                        BackgroundReadings.suspendForegroundCardChecks()
                        UserDefaults.standard.removeObject(forKey: BackgroundReadings.cardKey)
                        UserDefaults.standard.removeObject(forKey: BackgroundReadings.lastCardAttemptKey)
                        UserDefaults.standard.removeObject(forKey: BackgroundReadings.lastMarketAttemptKey)
                        BackgroundReadings.schedule()
                        await cardJournal.stopAutomaticCardChecks()
                        await WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
                        do { try await WebCheckInJournal.device.clear() }
                        catch {
                            websiteReset = .idle
                            errorMessage = String(localized: "Website sign-ins cleared. The saved web check-in couldn’t be removed. Open Web check-in rewards and choose Forget saved check-in.")
                            return
                        }
                        websiteReset = .cleared
                    }
                }
            } message: { Text("This clears website data and the saved web check-in. Your saved planet readings, shop display and play plans stay on this device.") }
            .sheet(isPresented: Binding(get: { managingData && !showingPlanetOverview }, set: { managingData = $0 })) {
                SavedDataView(files: journal, cards: cardJournal, imported: $roles, viewed: $savedCards)
            }
            .sheet(isPresented: Binding(get: { managingCompanion && !showingPlanetOverview }, set: { managingCompanion = $0 })) {
                CompanionConnectionView()
            }
            .sheet(isPresented: Binding(get: { showingReadingSettings && !showingPlanetOverview }, set: { showingReadingSettings = $0 })) {
                ReadingRefreshSettings(roles: savedCards)
            }
            .navigationDestination(for: PlanetReading.Role.self) { role in
                SavedPlanetView(role: role, journal: journal)
                    .onAppear { recentPlanet = .init(origin: .files, role: role) }
            }
            .task { await loadInitialJournal() }
            .alert("Planet journal", isPresented: Binding(get: { errorMessage != nil && !showingPlanetOverview }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK") { errorMessage = nil }
            } message: { Text(errorMessage ?? "") }
        }
        .environment(\.askAlmanac, { page in
            switch page {
            case .index:
                AnyView(homeList(planets: planets, initial: initial).navigationTitle("Almanac"))
            case .house(let role):
                AnyView(HouseGuideView(planets: planets, initial: planets.first { $0.role == role } ?? initial,
                                       files: journal, cards: cardJournal))
            }
        })
        .background {
            SharedFilePresentation(presenter: sharedFiles, files: journal, cards: cardJournal) { all, imported in
                readingsImported(all, imported: imported)
            }
        }
        .onOpenURL { url in
            #if targetEnvironment(simulator)
            // The system won't hand a test runner's file to a running app, so the journey names it in a link.
            if ProcessInfo.processInfo.arguments.contains("-JournalTestSharedFiles"), url.host == "shared-file" {
                sharedFiles.open(URL(fileURLWithPath: url.path))
                return
            }
            if ProcessInfo.processInfo.arguments.contains("-JournalTestQuickActions"),
               url.scheme == "planetjournal-widget", url.host == "quick-action",
               let action = JournalQuickAction(rawValue: url.lastPathComponent) {
                requests.quickAction = action
                return
            }
            #endif
            if url.isFileURL { sharedFiles.open(url) }
            else { requests.openWidgetLink(url) }
        }
        .onChange(of: readyRequest) { request in
            guard let request else { return }
            requests.pending = nil
            destination = request
        }
        .task(id: phase) {
            if phase == .active {
                orbitReadingRevision += 1
                reloadPictures()
                await CalendarReminders.device.refresh()
            }
        }
        .onChange(of: phase) { phase in
            if phase == .inactive { Task { await HomeScreenPlanUpdate.shared.save() } }
            if phase == .background { BackgroundReadings.schedule() }
        }
        .onReceive(NotificationCenter.default.publisher(for: DeviceJournal.cardDidChange).receive(on: RunLoop.main)) { change in
            guard let update = change.object as? DeviceJournal.CardUpdate else { return }
            Task { @MainActor in
                guard let journalID = try? await cardJournal.journalID(), update.scope.journalID == journalID else { return }
                orbitReadingRevision += 1
            }
        }
        .task(id: activeMarketGrant) {
            if let grant = activeMarketGrant { await foregroundMarket.keepCurrent(grant: grant) }
        }
        .task(id: activeCardRole) {
            guard let role = activeCardRole, let id = try? await cardJournal.journalID() else { return }
            let allowed = BackgroundReadings.currentPermission(BackgroundReadings.openingCardKey)
            await PlanetCardBrowser.keepCurrent(in: .init(journalID: id, role: role), journal: cardJournal, allowed: allowed) { _ in }
        }
        .confirmationDialog("Remove these shared copies?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { batch in
            Button("Remove shared copies", role: .destructive) {
                do {
                    guard let inbox = SharedScreenshots.device else { throw CocoaError(.fileNoSuchFile) }
                    try inbox.remove(batch)
                    reloadPictures()
                } catch { errorMessage = String(localized: "Couldn’t remove the shared copies. Try again.") }
            }
        } message: { _ in
            Text("Unfiled pictures will leave this inbox. Saved pages, counts and originals in Photos stay.")
        }
    }

    @MainActor private func loadInitialJournal() async {
        do {
            #if targetEnvironment(simulator)
            if loading { try await applySimulatorLaunchRequests() }
            #endif
            savedCards = try await cardJournal.roles()
            roles = try await journal.roles()
        } catch {
            errorMessage = String(localized: "Couldn’t open the saved journal.")
        }
        loading = false
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["JOURNAL_TEST_DIRECT_BACKGROUND_READINGS"] != nil {
            await BackgroundReadings.refresh()
        }
        #endif
    }

    #if targetEnvironment(simulator)
    @MainActor private func applySimulatorLaunchRequests() async throws {
        let environment = ProcessInfo.processInfo.environment
        if let action = environment["JOURNAL_TEST_PHONE_SEARCH"],
           let journey = environment["JOURNAL_TEST_CHAT_PAGE"].flatMap(UUID.init(uuidString:)) {
            let book = MemoryBook.device
            let scope = PlayGoalScope(journalID: journey, role: .init(uid: "42", server: "fixture"))
            let page = try await book.save(id: journey, in: scope, title: "Bakery corner",
                                           playerText: "A new shelf beside the window.", place: "Lantern Cove")
            switch action {
            case "move":
                try await book.move(page, from: scope, to: .personal)
            case "hide":
                _ = try await book.revise(page, in: scope, correction: "", allowsRecall: false)
            case "delete":
                try await book.forget(page, in: scope)
            default:
                break
            }
            let target: JournalSearchRoute.Target = action == "place" ? .place("Lantern Cove") : .page(page.id)
            let route = JournalSearchRoute(scope: scope, target: target)
            let activity = NSUserActivity(activityType: CSSearchableItemActionType)
            activity.userInfo = [CSSearchableItemActivityIdentifier: try route.identifier()]
            JournalSearch.shared.open(activity)
        }
        if environment["JOURNAL_TEST_RETIRE_CARD_CHECK"] == "1" {
            do {
                let passed = try await PlanetCardBrowser.qualifyRetiredCardCheck(in: cardJournal)
                errorMessage = passed ? "Card check retired after one request; saved reading unchanged." : "Card retirement fixture failed."
            } catch { errorMessage = "Card retirement fixture failed: \(error)" }
        }
        if environment["JOURNAL_TEST_CANCEL_CARD_CHECK"] == "1" {
            do { errorMessage = try await PlanetCardBrowser.qualifyCancelledCardCheck(in: cardJournal) }
            catch { errorMessage = "Cancelled Card fixture failed: \(error)" }
        }
        if environment["JOURNAL_TEST_CARD_SESSION"] == "1" {
            do { errorMessage = try await PlanetCardBrowser.qualifySessionContinuity(in: cardJournal) }
            catch { errorMessage = "Card fixture failed during \(PlanetCardBrowser.qualificationStage): \(error)" }
        }
        if environment["JOURNAL_TEST_MARKET_SESSION"] == "1" {
            errorMessage = try await ForegroundMarket.shared.qualifySessionContinuity()
        }
        if let source = environment["JOURNAL_TEST_V22_PLAYER"],
           let id = environment["JOURNAL_TEST_V22_ID"].flatMap(UUID.init(uuidString:)) {
            let file = URL.documentsDirectory.appendingPathComponent("Synthetic v22 player \(id.uuidString).json")
            try Data(source.utf8).write(to: file, options: .atomic)
        }
        if environment["JOURNAL_TEST_QUEUE_SCREENSHOT"] == "1",
           let url = Bundle.main.url(forResource: "sample-crop-bag", withExtension: "png") {
            var intent = QueuePlanetScreenshotIntent()
            intent.picture = IntentFile(data: try Data(contentsOf: url), filename: "sample-crop-bag.png", type: .png)
            _ = try await intent.perform()
            reloadPictures()
        }
        if let time = environment["JOURNAL_TEST_FIRST_MOVE"] {
            let minutes: Int? = Int(time)
            var intent = PlanFirstMoveIntent()
            intent.minutes = minutes
            _ = try await intent.perform()
        }
        if let query = environment["JOURNAL_TEST_FIND_GOALS"] {
            var intent = FindSavedGoalsIntent()
            intent.query = query
            _ = try await intent.perform()
        }
        if let end = environment["JOURNAL_TEST_SHOP_REMINDER"], let seconds = Double(end) {
            requests.openShopReminder(periodEnd: seconds)
        }
        if let alert = environment["JOURNAL_TEST_PRICE_NOTICE"], let crop = environment["JOURNAL_TEST_PRICE_CROP"],
           environment["JOURNAL_TEST_PLAY_PLAN"] != nil {
            let notice = try JSONDecoder().decode(PriceNotice.self, from: Data(alert.utf8))
            requests.pending = .priceNotice(notice, crop: crop)
        }
        if let title = environment["JOURNAL_TEST_CALENDAR_REMINDER"], environment["JOURNAL_TEST_PLAY_PLAN"] != nil,
           let receipt = CalendarReminders.device.saved.first(where: { $0.occasion.title == title }) {
            requests.pending = .calendarReminder(receipt)
        }
    }
    #endif

    @ViewBuilder private var websiteResetNotice: some View {
        if clearingSignIn {
            ProgressView("Clearing website data…").padding()
        } else if websiteReset == .cleared {
            VStack(alignment: .leading, spacing: 8) {
                Text("Website data cleared").font(.headline)
                Text("Saved readings, plans and prices are still here. Switching accounts? Check your shop history first. Bids have no planet ID.")
                    .font(.subheadline)
                HStack {
                    Button("Review home crop bids") {
                        websiteReset = .idle
                        destination = .shop(reminderEnd: nil)
                    }
                    Spacer()
                    Button("Done") { websiteReset = .idle }
                }
            }
            .padding()
            .background(.regularMaterial)
        }
    }

    private var pageImportsScreenshots: Bool {
        if let phoneRoom { return phoneRoom == .journal }
        guard showsWideBook, !showingCard else { return false }
        if showingPlanetOverview { return [.devicePlan, .journal, .shop].contains(overviewPage) }
        return bookRoom == .journal || bookRoom == .market
    }

    @ToolbarContentBuilder
    private func journalToolbar(planets: [FirstMoveView.Planet]) -> some ToolbarContent {
        ToolbarItemGroup(placement: .automatic) {
            #if targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-JournalWidgetLinkInRoom"),
               let link = JournalWidgetRoute.landmark {
                Button { requests.openWidgetLink(link) } label: {
                    Label("Open widget link", systemImage: "link").labelStyle(.iconOnly)
                }
            }
            #endif
            // The page in front shares this navigation bar. Some bring an import of their own.
            if !pageImportsScreenshots {
                ScreenshotButton(planets: planets, files: journal, cards: cardJournal)
                    .disabled(loading || importing)
            }
        }
        // On its own side it stays put while a page brings its buttons. Next to them, iOS 26 joins them on one piece of glass.
        ToolbarItem(placement: .topBarLeading) { optionsMenu() }
    }

    private func optionsMenu(compact: Bool = false, reading: FirstMoveView.Planet? = nil) -> some View {
        Menu {
                Button("Your planet", action: openPlanetOverview)
                    .accessibilityIdentifier("open-planet-overview")
                Button("Reading status") { orbitDestination = .readingStatus }
                    .accessibilityIdentifier("open-reading-status")
                    .disabled(clearingSignIn)
                if let reading {
                    Button(reading.origin == .planetCard ? String(localized: "Open saved Planet Card") : String(localized: "Open imported readings")) {
                        orbitDestination = .reading(reading)
                    }
                    .disabled(loading || importing)
                }
                Picker("Game language", selection: $gameLanguageOverride) {
                    Text("Follow app language").tag(nil as String?)
                    ForEach(GameLanguage.allCases, id: \.self) { language in
                        Text(language.label).tag(Optional(language.rawValue))
                    }
                }
                // Without this, a menu lists every choice in place, with no word on what they are.
                .pickerStyle(.menu)
                .accessibilityIdentifier("game-language")
                Picker("Sprout chat provider", selection: $sproutEntry) {
                    ForEach(SproutEntry.allCases) { provider in Text(provider.menuTitle).tag(provider) }
                }
                .pickerStyle(.menu)
                Button("Manage saved data") { managingData = true }
                    .disabled(loading || importing || clearingSignIn)
                Button("Companion MCP") { managingCompanion = true }
                    .disabled(loading || importing || clearingSignIn)
                Button("Reading refresh settings") { showingReadingSettings = true }
                    .disabled(loading || clearingSignIn)
                Button("Clear game website sign-ins", role: .destructive) { confirmingSignOut = true }
                    .disabled(clearingSignIn)
                Button("About Dear Little Planet") { orbitDestination = .about }
                    .accessibilityIdentifier("open-about")
        } label: {
            if compact {
                Group {
                    if dynamicTypeSize.isAccessibilitySize {
                        Image(systemName: "globe")
                    } else {
                        Label("Planet", systemImage: "chevron.down")
                    }
                }
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .frame(minHeight: 44)
                    .background(.white.opacity(0.13), in: Capsule())
            } else {
                Text("Options")
            }
        }
        .accessibilityLabel("Options")
    }

    private func tabletBook(size: CGSize, cardInBook: Bool, planets: [FirstMoveView.Planet],
                            initial: FirstMoveView.Planet?, marketScreenshots: ScreenshotButton) -> some View {
        let wide = wideBookWindow ?? Self.prefersWideBook(size)
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        let isReadingRoom = isPad && (bookRoom == .journal || bookRoom == .almanac)
        let compactCover = isReadingRoom && size.width < 600
        let coverWidth = isReadingRoom ? min(size.width * 0.30, 340) : min(size.width * 0.43, 520)
        let stackHeight = size.height * 0.44
        let portraitCover = !wide && cardInBook
        // The unfolded Duo has a wide but short book. Leave room below the globe
        // for its current visit action and the persistent Ask control.
        let wideArtworkHeight = min(size.width * 0.37, size.height * 0.48, 440)
        let todayArtworkHeight = max(120, min(wideArtworkHeight, size.height - 410))
        let artworkHeight = wide ? (bookRoom == .today ? todayArtworkHeight : max(180, wideArtworkHeight))
            : max(88, min(stackHeight, 380) - (portraitCover ? 84 : 208))
        // Before a planet is connected the card is the page's purpose. A short cover would cut its buttons off.
        let shortCover = wide ? size.height < 720 : size.width >= 600 && size.height < 900
        let firstVisit: OrbitFirstVisitShape? = planets.isEmpty && !loading && errorMessage == nil && !showingCard
            && !dynamicTypeSize.isAccessibilitySize && shortCover ? (wide ? .aboveCard : .besideCard) : nil
        let planetHeight = switch firstVisit {
        case .aboveCard: CGFloat(150)
        case .besideCard: max(88, stackHeight - 234)
        case nil: artworkHeight
        }
        // Beside its actions the globe leaves the rest of an upright iPad to the book.
        let coverHeight = portraitCover ? min(stackHeight, artworkHeight + 150) : stackHeight
        let layout = wide ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 12))
        return layout {
            VStack(spacing: 8) {
                ScrollView {
                    orbitCover(planets: planets, initial: initial, bookNavigation: true,
                               landscapeHeight: planetHeight,
                               landscapeBesideActions: portraitCover, findingPlanetInBook: cardInBook && showingCard,
                               compactFirstVisit: firstVisit)
                        .sealed()
                        .frame(maxWidth: .infinity)
                }
                .frame(height: compactCover ? 0 : nil)
                .clipped()
                .disabled(compactCover)
                .accessibilityHidden(compactCover)
                if !showingCard && !showingPlanetOverview {
                    orbitSharedScreenshots { bookScreenshotReview = .inbox }
                }
                orbitSproutButton(enabled: !loading && !importing)
                    .environment(\.colorScheme, .dark)
            }
            .frame(width: wide ? coverWidth : nil, height: wide || compactCover ? nil : coverHeight)
            tabletBookPages(cardInBook: cardInBook, planets: planets, initial: initial,
                            marketScreenshots: marketScreenshots)
                .sealed()
        }
        .padding(12)
        .background { OrbitPalette.sky.ignoresSafeArea() }
        .toolbarColorScheme(.dark, for: .navigationBar)
    }

    private nonisolated static func prefersWideBook(_ size: CGSize) -> Bool {
        size.width >= 860 && size.width >= size.height * 1.05
    }

    private func tabletBookPages(cardInBook: Bool, planets: [FirstMoveView.Planet],
                                 initial: FirstMoveView.Planet?, marketScreenshots: ScreenshotButton) -> some View {
        let edge = RoundedRectangle(cornerRadius: 28)
        let fill = reduceTransparency ? OrbitPalette.night : OrbitPalette.panel
        return VStack(spacing: 6) {
            bookNavigation
            if cardInBook && showingCard {
                planetCard(inBook: true).sealed()
            } else if showingPlanetOverview && (planetOverviewInBook ?? cardInBook) {
                planetOverview(planets: planets, initial: initial, inBook: true).sealed()
            } else {
                NavigationStack {
                    bookPage(planets: planets, initial: initial, marketScreenshots: marketScreenshots, cardInBook: cardInBook)
                        .sealed()
                        .scrollContentBackground(.hidden)
                        .navigationBarTitleDisplayMode(.inline)
                        .accessibilityHidden(bookScreenshotReview != nil)
                        .toolbar(bookScreenshotReview != nil || bookRoom == .today ? .hidden : .automatic, for: .navigationBar)
                }
                .id(bookRoom)
                .opacity(bookScreenshotReview == nil ? 1 : 0)
                .accessibilityHidden(bookScreenshotReview != nil)
                .allowsHitTesting(bookScreenshotReview == nil)
                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named(journalWindowSpace)) }) {
                    bookPageFrame = $0
                }
            }
        }
        .padding(8)
        .background(fill, in: edge)
        .clipShape(edge)
        .overlay { edge.strokeBorder(.white.opacity(0.25)).allowsHitTesting(false) }
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder private func screenshotReview(_ review: BookScreenshotReview,
                                                planets: [FirstMoveView.Planet]) -> some View {
        switch review {
        case .inbox:
            VStack(spacing: 0) {
                ScreenshotBookHeader(title: String(localized: "Shared screenshots"), identifier: "close-book-shared-screenshots") {
                    bookScreenshotReview = nil
                }
                sharedScreenshotList(planets: planets) { batch, planet in
                    bookScreenshotReview = .shared(batch, planet, returnToInbox: true)
                }
            }
        case .picture(let scope, let name, let place):
            ScreenshotInbox(scope: scope, name: name, shared: nil, place: place, inBook: true) {
                bookScreenshotReview = nil
            }
        case .shared(let batch, let planet, let returnToInbox):
            let close = {
                reloadPictures()
                bookScreenshotReview = returnToInbox ? .inbox : nil
            }
            if let planet {
                PlanetInbox(planet: planet, journal: planet.origin == .planetCard ? cardJournal : journal,
                            shared: batch, inBook: true, close: close)
            } else {
                ScreenshotInbox(scope: .personal, name: String(localized: "Personal journal"), shared: batch, inBook: true, close: close)
            }
        }
    }

    private static let typingBegan = NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)
        .merge(with: NotificationCenter.default.publisher(for: UITextView.textDidBeginEditingNotification))

    private static func isInSheet(_ field: UIView?) -> Bool {
        guard let sheet = field?.window?.rootViewController?.presentedViewController else { return false }
        return !(sheet is UISearchController)
    }

    private func compactOpening(planets: [FirstMoveView.Planet], initial: FirstMoveView.Planet?) -> some View {
        let openingTransition: AnyTransition = reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity)
        return ZStack(alignment: .top) {
            // The book carries the journal's search. On an iPhone Duo the title bar never shows one
            // that a page inside the book brings along while its saved pages are already there.
            if phoneRoom != nil {
                Color.clear.frame(height: 0).accessibilityHidden(true)
                    .modifier(JournalRoomSearch(active: (swipedFrom ?? phoneRoom) == .journal, query: $phoneJournalQuery))
                    .onDisappear { phoneJournalQuery = "" }
            }
            if let phoneRoom {
                phoneBook(room: phoneRoom, planets: planets, initial: initial)
                    .sealed()
                    .padding(.top, phoneDockHeight)
                    .transition(openingTransition)
                    .zIndex(1)
                phoneBookDock(room: phoneRoom, planets: planets, initial: initial)
                    .sealed()
                    .environment(\.colorScheme, .dark)
                    .transition(.opacity)
                    .zIndex(2)
            } else {
                // A mounted Orbit list exposes its controls to accessibility inside the book.
                VStack(spacing: 0) {
                    // Bound the list above the dock so a tappable row cannot sit behind a room button.
                    GeometryReader { opening in
                        homeList(planets: planets, initial: initial, openingHeight: opening.size.height)
                            .sealed()
                            .listStyle(.plain)
                    }
                    .background {
                        // The clock has its own column beside the page on an iPhone Duo. The sky reaches behind it.
                        OrbitCoverSky(firstEvening: planets.isEmpty && !loading && errorMessage == nil)
                            .ignoresSafeArea(edges: .horizontal)
                    }
                    .clipShape(ClippedBelow())
                    orbitSharedScreenshots { orbitDestination = .sharedScreenshots }
                    phoneRoomControls()
                }
                .environment(\.colorScheme, .dark)
                .transition(.opacity)
            }
            if let phoneOrbitFrame, !reduceMotion {
                movingPhonePlanet(from: phoneOrbitFrame, shaded: planets.isEmpty && !loading && errorMessage == nil)
                    .zIndex(3)
            }
        }
        .coordinateSpace(name: phonePlanetGeometry)
        .clipShape(ClippedBelow())
        .background {
            if phoneRoom == nil {
                TimelineView(.everyMinute) { clock in
                    let firstEvening = planets.isEmpty && !loading && errorMessage == nil
                    let late = OrbitPalette.usesLateSky(at: clock.date, firstEvening: firstEvening)
                    late ? OrbitPalette.lateHorizon : OrbitPalette.dayHorizon
                }
                .overlay(alignment: .top) { OrbitPalette.night.frame(height: 60) }
                .ignoresSafeArea()
            } else {
                OrbitPalette.sky.ignoresSafeArea()
            }
        }
    }

    private func movingPhonePlanet(from orbit: CGRect, shaded: Bool) -> some View {
        let dock = CGRect(x: phoneDockInset + (phoneDockPlanetTarget - phoneDockPlanetSize) / 2,
                          y: (phoneDockHeight - phoneDockPlanetSize) / 2,
                          width: phoneDockPlanetSize, height: phoneDockPlanetSize)
        return PhonePlanetInFlight(progress: phoneRoom == nil ? 0 : 1,
                                   orbit: phonePlanetFlight?.orbit ?? orbit, dock: dock,
                                   bearing: orbitBearing, shaded: shaded, visible: phonePlanetFlight != nil)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }

    private struct PhonePlanetInFlight: View, Animatable {
        var progress: Double
        let orbit: CGRect
        let dock: CGRect
        let bearing: Double
        let shaded: Bool
        let visible: Bool

        var animatableData: Double {
            get { progress }
            set { progress = newValue }
        }

        var body: some View {
            OrbitLandscape(rotation: bearing * (1 - progress), shade: shaded ? 1 - progress : 0,
                           shadowRadius: 20 * CGFloat(1 - progress))
                .frame(width: between(orbit.width, dock.width), height: between(orbit.height, dock.height))
                .position(x: between(orbit.midX, dock.midX), y: between(orbit.midY, dock.midY))
                .opacity(visible ? 1 : 0)
                .transaction { $0.animation = nil }
        }

        private func between(_ start: CGFloat, _ end: CGFloat) -> CGFloat {
            start + (end - start) * CGFloat(progress)
        }
    }

    @ViewBuilder
    private func destinationPage(planets: [FirstMoveView.Planet], initial: FirstMoveView.Planet?,
                                 marketScreenshots: ScreenshotButton) -> some View {
        switch destination {
        case .firstMove(let minutes):
            FirstMoveView(files: journal, cards: cardJournal, planets: planets, initial: initial, minutes: minutes)
        case .findGoals(let query):
            SavedGoalSearch(files: journal, cards: cardJournal, planets: planets, query: query)
        case .shop(let end):
            HomeShopView(reminderEnd: end, screenshots: marketScreenshots)
        case .calendarReminder(let receipt):
            CalendarReminderDestination(receipt: receipt)
        case .priceNotice(let notice, let crop):
            PriceNoticeView(notice: notice, crop: crop)
        case .widgetLandmark:
            WidgetLandmarkDestination(files: journal, cards: cardJournal, planets: planets)
        case .widgetPlan:
            HomeScreenPlanDestination(files: journal, cards: cardJournal, planets: planets, initial: initial)
        case .journalSearch(let route):
            JournalSearchDestination(route: route)
        case .shortcut(let route):
            if route.page == .market {
                HomeShopView(screenshots: marketScreenshots)
            } else if route.page == .goals && route.scope == nil {
                SavedGoalSearch(files: journal, cards: cardJournal, planets: planets, query: "")
            } else {
                PlanetShortcutDestination(route: route)
            }
        case nil:
            EmptyView()
        }
    }

    private func homeList(planets: [FirstMoveView.Planet], initial: FirstMoveView.Planet?,
                          openingHeight: CGFloat? = nil, inBook: Bool = false) -> some View {
        let cover = openingHeight != nil
        // A plain list has no margin of its own on an iPhone Duo. Its words would start at the edge of the glass.
        let insets = cover ? EdgeInsets(top: 11, leading: 20, bottom: 11, trailing: 20) : nil
        return GuideRoom(plain: cover) {
            if let openingHeight {
                orbitCover(planets: planets, initial: initial, openingHeight: openingHeight)
                    .sealed()
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            } else {
                almanacSections(planets: planets, initial: initial)
            }
            Group {
                if !cover { sharedScreenshotRows(planets: planets) }
                if cover { outingLink(planets: planets, initial: initial) }
                if !cover && !loading && planets.isEmpty {
                    Button {
                        orbitDestination = .sample
                    } label: {
                        HStack(spacing: 12) {
                            if let sprout = Self.sprout {
                                Image(uiImage: sprout)
                                    .renderingMode(.original)
                                    .resizable()
                                    .frame(width: 52, height: 52)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .accessibilityHidden(true)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Explore a sample planet").font(.headline)
                                Text("Try it offline without signing in.")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .accessibilityLabel("Explore a sample planet")
                    .accessibilityHint("Try it offline without signing in.")
                }
                RoomLink("Find goals and clues") {
                    SavedGoalSearch(files: journal, cards: cardJournal, planets: planets)
                }
                .disabled(loading || importing)
                Section {
                    RoomLink("Reading status") {
                        readingStatus(planets: planets)
                    }
                    .disabled(clearingSignIn)
                    if !planets.isEmpty {
                        Button("Open HoYoLAB Planet Card", action: openPlanetCard)
                            .disabled(loading || importing || clearingSignIn)
                    }
                    ForEach(savedCards, id: \.self) { role in
                        NavigationLink {
                            SavedPlanetView(role: role, journal: cardJournal)
                                .onAppear { recentPlanet = .init(origin: .planetCard, role: role) }
                        } label: { PlanetLabel(role: role, journal: cardJournal, updating: showingCard) }
                        .accessibilityIdentifier("saved-card-\(role.uid)-\(role.server)")
                    }
                } header: { GuideHeading("Planet Cards") } footer: {
                    Text("Sign in on HoYoLAB, open a planet and review its progress before saving it here.")
                        .listRowInsets(insets)
                }
                GuideSection("Imported planets") {
                    if loading {
                        ProgressView()
                    } else if roles.isEmpty {
                        Text(savedCards.isEmpty ? String(localized: "No readings saved on this device.") : String(localized: "No readings imported from Files.")).foregroundStyle(.secondary)
                    }
                    ForEach(roles, id: \.self) { role in
                        NavigationLink(value: role) {
                            PlanetLabel(role: role, journal: journal, updating: importing)
                        }
                    }
                }
                Section {
                    JournalImportButton(title: importing ? String(localized: "Importing…") : String(localized: "Import progress readings"),
                                        select: importReadings, choosing: $choosingFile, fileKind: .readings)
                        .disabled(loading || importing)
                } footer: {
                    Text("Import planet and galaxy names, progress, resident rosters and any profile activity from a readings file, including login times and status when checked.")
                        .listRowInsets(insets)
                }
                if !planets.isEmpty {
                    Section {
                        Button("Explore a sample planet") { orbitDestination = .sample }
                    }
                }
                if cover { almanacSections(planets: planets, initial: initial, includeOuting: false) }
                RoomLink("About Dear Little Planet") { JournalAboutView() }
            }
            .listRowInsets(insets)
            .environment(\.guideRowInsets, insets)
        }
        // Inside the book the panel is the ground. The list's own is black there.
        .scrollContentBackground(cover || inBook ? .hidden : .automatic)
    }

    @ViewBuilder private func sharedScreenshotRows(planets: [FirstMoveView.Planet],
        showHeading: Bool = true,
        openInBook: ((SharedScreenshots.Batch, FirstMoveView.Planet?) -> Void)? = nil) -> some View {
        if !loading && (!batches.isEmpty || sharedPicturesUnavailable) {
            Section {
                if sharedPicturesUnavailable {
                    Text("Couldn’t open shared screenshots.")
                    Button("Try shared screenshots again", action: reloadPictures)
                }
                ForEach(batches.reversed()) { batch in
                    let open = openInBook.map { handler in { (planet: FirstMoveView.Planet?) in handler(batch, planet) } }
                    ScreenshotButton(planets: planets, files: journal, cards: cardJournal,
                                     shared: batch, openInBook: open, changed: reloadPictures)
                        .disabled(sharedPicturesUnavailable)
                        .swipeActions {
                            if !sharedPicturesUnavailable {
                                Button("Remove", role: .destructive) { removing = batch }
                            }
                        }
                }
            } header: {
                if showHeading { Text("Shared screenshots") }
            } footer: {
                if sharedPicturesUnavailable {
                    Text("You can still use Add screenshots to choose pictures from Photos or Files.")
                } else {
                    Text("Choose where to file these pictures. Write along can save scenes, and clear counts can update a planet’s bag. Swipe to remove the shared copies when finished.")
                }
            }
        }
    }

    private func journalRoom(planets: [FirstMoveView.Planet], showChrome: Bool = true,
                             title: String = BookRoom.journal.navigationTitle, query: Binding<String>? = nil,
                             openScreenshotReview: ((PlayGoalScope, String, String?) -> Void)? = nil) -> some View {
        let openShared: ((SharedScreenshots.Batch, FirstMoveView.Planet?) -> Void)? = openScreenshotReview.map { _ in
            { batch, planet in bookScreenshotReview = .shared(batch, planet, returnToInbox: false) }
        }
        return JournalRoom(files: journal, cards: cardJournal, planets: planets, openScreenshotReview: openScreenshotReview,
                    pendingScreenshots: sharedScreenshotCount,
                    screenshotsUnavailable: !loading && sharedPicturesUnavailable, showChrome: showChrome,
                    title: title, query: query) {
            sharedScreenshotList(planets: planets, openInBook: openShared)
        }
    }

    private var sharedScreenshotCount: Int {
        guard !loading && !sharedPicturesUnavailable else { return 0 }
        return batches.reduce(0) { $0 + $1.pictures.count }
    }

    @ViewBuilder private func orbitSharedScreenshots(open: @escaping () -> Void) -> some View {
        let count = sharedScreenshotCount
        if count > 0 || (!loading && sharedPicturesUnavailable) {
            Button(action: open) {
                let title = sharedPicturesUnavailable ? String(localized: "Check shared screenshots") :
                    String(localized: "Review \(count) shared screenshots", locale: PlayerLanguage.locale)
                OrbitHomeAction(title: title, symbol: "photo.on.rectangle")
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 12)
            .accessibilityIdentifier("orbit-shared-screenshots")
        }
    }

    private func sharedScreenshotList(planets: [FirstMoveView.Planet],
        openInBook: ((SharedScreenshots.Batch, FirstMoveView.Planet?) -> Void)? = nil) -> some View {
        GuideRoom {
            sharedScreenshotRows(planets: planets, showHeading: false, openInBook: openInBook)
            if !loading && batches.isEmpty && !sharedPicturesUnavailable {
                Text("No shared pictures to review.").foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Shared screenshots")
    }

    private struct JournalRoom<Review: View>: View {
        let files: DeviceJournal
        let cards: DeviceJournal
        let planets: [FirstMoveView.Planet]
        let openScreenshotReview: ((PlayGoalScope, String, String?) -> Void)?
        let pendingScreenshots: Int
        let screenshotsUnavailable: Bool
        let showChrome: Bool
        let title: String
        let query: Binding<String>?
        @ViewBuilder let review: () -> Review
        @State private var showingReview = false

        var body: some View {
            VStack(spacing: 0) {
                if pendingScreenshots > 0 || screenshotsUnavailable {
                    Button { showingReview = true } label: {
                        HStack {
                            Text(screenshotsUnavailable ? String(localized: "Check shared screenshots") : String(localized: "Review shared screenshots"))
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            if pendingScreenshots > 0 {
                                Text(pendingScreenshots.formatted()).monospacedDigit()
                            }
                        }
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .foregroundStyle(.primary)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 12)
                    .accessibilityIdentifier("open-shared-journal-screenshots")
                }
                MemoryBookView(files: files, cards: cards, planets: planets, openScreenshotReview: openScreenshotReview,
                               showRoomChrome: showChrome, title: title, roomQuery: query)
            }
            .guideRoomGround()
            .navigationTitle(title)
            .navigationDestination(isPresented: $showingReview, destination: review)
        }
    }

    private func outingLink(planets: [FirstMoveView.Planet], initial: FirstMoveView.Planet?) -> OutingLink {
        OutingLink(files: journal, cards: cardJournal, planets: planets, initial: initial, busy: loading || importing)
    }

    private func almanacSections(planets: [FirstMoveView.Planet], initial: FirstMoveView.Planet?,
                                 includeOuting: Bool = true) -> AlmanacLinks {
        AlmanacLinks(files: journal, cards: cardJournal, planets: planets, initial: initial,
                     busy: loading || importing, includeOuting: includeOuting, openOverview: openPlanetOverview)
    }

    @ViewBuilder
    private func orbitPage(planets: [FirstMoveView.Planet]) -> some View {
        switch orbitDestination {
        case .sprout(let planet, let focusDraft):
            if let planet, planets.contains(planet) {
                SproutPlanetChat(role: planet.role, journal: planet.origin == .planetCard ? cardJournal : journal,
                                 entry: sproutEntry, focusDraftOnOpen: focusDraft)
            } else if planets.isEmpty {
                PlanetChat(scope: .personal, cards: [], goals: .device, entry: sproutEntry, focusDraftOnOpen: focusDraft)
            } else {
                SproutJournals(planets: planets, files: journal, cards: cardJournal, entry: sproutEntry, focusDraftOnOpen: focusDraft)
            }
        case .sample:
            SamplePlanetView(exitSample: { exit in
                let room: BookRoom
                switch exit {
                case .journal: room = .journal
                case .market: room = .market
                case .almanac: room = .almanac
                }
                orbitDestination = nil
                selectBookRoom(room)
                phoneRoom = room
            })
        case .reading(let planet):
            SavedPlanetView(role: planet.role, journal: planet.origin == .planetCard ? cardJournal : journal)
                .onAppear { recentPlanet = planet }
        case .readingStatus:
            readingStatus(planets: planets)
        case .about:
            JournalAboutView()
        case .sharedScreenshots:
            sharedScreenshotList(planets: planets)
        case .place(let scope, let name, let place):
            DatedPages(scope: scope, name: name, startingAt: place)
        case nil:
            EmptyView()
        }
    }

    private func openPlanetCard() {
        websiteReset = .idle
        tookBackCard = false
        showingPlanetOverview = false
        showingCard = true
    }

    private func openPlanetOverview() {
        showingCard = false
        overviewPage = .readings
        // Moving between the book and its modal copy would reset the open destination.
        planetOverviewInBook = UIDevice.current.userInterfaceIdiom == .pad
            ? canShowPlanetOverviewInBook && !dynamicTypeSize.isAccessibilitySize : nil
        showingPlanetOverview = true
    }

    private func planetCard(inBook: Bool) -> some View {
        PlanetCardSheet(endBookReading: inBook ? { showingCard = false } : nil) { card, allowed in
            let saved = try await cardJournal.save(card, allowed: allowed)
            #if targetEnvironment(simulator)
            try await prepareTodayEvidenceFixture(for: card)
            #endif
            cardReceipt = CardReceipt(reading: card, canUndo: saved.firstForPlanet, previousPlanet: recentPlanet)
            savedCards = saved.roles
            recentPlanet = .init(origin: .planetCard, role: card.role)
            orbitReadingRevision += 1
        }
    }

    #if targetEnvironment(simulator)
    /// Populate the ordinary isolated simulator journals for a dense Today render.
    /// The app's normal view still loads and derives its route from these saved records.
    private func prepareTodayEvidenceFixture(for card: PlanetReading) async throws {
        let process = ProcessInfo.processInfo
        let environment = process.environment
        guard let planID = environment["JOURNAL_TEST_PLAY_PLAN"], UUID(uuidString: planID) != nil,
              let shopID = environment["JOURNAL_TEST_AUTOMATIC_SHOP_ID"], UUID(uuidString: shopID) != nil,
              process.arguments.contains("-ReviewSampleBoard"),
              let cardID = UserDefaults.standard.string(forKey: "viewedPlanetCardJournal"), UUID(uuidString: cardID) != nil,
              process.arguments.contains("-viewedPlanetCardJournal")
        else { return }
        let scope = PlayGoalScope(journalID: try await cardJournal.journalID(), role: card.role)
        let goals = PlayGoalJournal.device
        let previous = try await goals.read(scope)
        guard previous.goals.isEmpty else { return }
        if environment["JOURNAL_TEST_GAME_NAMES"] != nil {
            let card = try JSONDecoder().decode(RecipeGuide.Recipe.self, from: Data(#"""
            {"id":"recipe.2","slug":"moon-cake","name":{"eng":"Moon cake"},
             "materials":[{"qty":1,"item":{"id":"crop.1","name":{"eng":"Moonberry"}}}]}
            """#.utf8))
            let recipe = SavedRecipe(card)
            var goal = PlayGoal(title: recipe.defaultGoalTitle, priority: 5, minutes: 5)
            goal.recipe = recipe
            try await goals.setMinutes(15, in: scope)
            try await goals.save(goal, in: scope)
            try await goals.save(PlayGoal(title: "Visit Moonberry Hill", priority: 4, minutes: 4), in: scope)
            return
        }
        guard let shopJSON = environment["JOURNAL_TEST_TODAY_EVIDENCE"] else { return }
        let shop = try JSONDecoder().decode(HomeShopReading.self, from: Data(shopJSON.utf8))
        _ = try await HomeShopJournal.appDisplay.save(shop)
        try await goals.recordCrops([("fixture-wheat", "Wheat", 6), ("fixture-plums", "Plums", 4)], in: scope)
        try await goals.setMinutes(15, in: scope)
        try await goals.save(PlayGoal(title: "Price the wheat", priority: 5, minutes: 3), in: scope)
        try await goals.save(PlayGoal(title: "Walk by the river", priority: 4, minutes: 6), in: scope)
        try await goals.save(PlayGoal(title: "Leave a gift", priority: 3, minutes: 4), in: scope)
        let guideJSON = #"{"sections":[{"id":"footprints","rows":[{"task":{"eng":"Pick a fruit"},"goal":{"eng":"Pick a fruit"}},{"task":{"eng":"Walk by the river"},"goal":{"eng":"Walk by the river"}}]},{"id":"mingle","rows":[{"task":{"eng":"Leave a gift"}}]}]}"#
        let guide = try JSONDecoder().decode(DailyGuide.self, from: Data(guideJSON.utf8))
        let checklist = DailyGuide.Checklist(guide: guide, openIDs: guide.entries.map(\.id), evidence: "Synthetic player checklist")
            .changing(guide.entries[0].id, done: true)
        try await goals.saveChecklist(checklist, replacing: previous.checklist, in: scope)
    }
    #endif

    private func undoCardSave(_ receipt: CardReceipt) {
        guard !undoingCard else { return }
        undoingCard = true
        Task { @MainActor in
            defer { undoingCard = false }
            do {
                savedCards = try await cardJournal.undoFirstCard(receipt.reading)
                recentPlanet = receipt.previousPlanet
                orbitReadingRevision += 1
                cardReceipt = nil
                tookBackCard = true
                UIAccessibility.post(notification: .announcement,
                                     argument: "Planet Card taken back. Your game sign-in is still on this device.")
            } catch PlanetHistory.RemovalError.changedReadings {
                cardReceipt = nil
                errorMessage = String(localized: "The saved readings have changed. Open the saved Planet Card to review the current readings.")
            } catch {
                errorMessage = String(localized: "Couldn’t take back that Planet Card. Try again.")
            }
        }
    }

    private func keptCardReceipt(_ receipt: CardReceipt) -> some View {
        let device = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        let layout = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 10))
        return VStack(alignment: .leading, spacing: 6) {
            layout {
                Label {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Kept on this \(device)").font(.subheadline.weight(.semibold))
                        Text("Planet Card · read \(receipt.reading.observedAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(.footnote)
                    }
                } icon: {
                    Image(systemName: "checkmark").foregroundStyle(Color(red: 0.13, green: 0.39, blue: 0.25))
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("planet-card-kept")
                if receipt.canUndo {
                    Button("Undo") { undoCardSave(receipt) }
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .background { Capsule().strokeBorder(OrbitPalette.honeyInk.opacity(0.35)) }
                        .buttonStyle(.plain)
                        .disabled(undoingCard)
                        .accessibilityHint("Take back this Planet Card reading. Your game sign-in stays.")
                        .accessibilityIdentifier("undo-planet-card-save")
                }
            }
            Button(action: { showingReadingSettings = true }) {
                Text(allowOpeningCard ? String(localized: "Checks during use · Reading settings") :
                        foregroundCardChoice == false ? String(localized: "Manual Card checks · Reading settings") : String(localized: "Checks in visits and chat · Reading settings"))
                    .font(.footnote.weight(.semibold))
                    .frame(minHeight: 44, alignment: .leading)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("kept-card-reading-settings")
        }
        .foregroundStyle(OrbitPalette.honeyInk)
        .padding(12)
        .background(Color(red: 1, green: 0.97, blue: 0.90), in: RoundedRectangle(cornerRadius: 18))
        .transition(.opacity)
    }

    private func planetOverview(planets: [FirstMoveView.Planet], initial: FirstMoveView.Planet?, inBook: Bool) -> some View {
        Group {
            if inBook {
                GeometryReader { book in
                    let stacksOverview = UIDevice.current.userInterfaceIdiom == .pad && book.size.width < 540
                    let layout = stacksOverview ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
                    layout {
                        VStack(spacing: 0) {
                            HStack(spacing: 10) {
                                Button {
                                    showingPlanetOverview = false
                                } label: {
                                    Image(systemName: "xmark")
                                        .frame(width: 44, height: 44)
                                        .background(.white.opacity(0.10), in: Circle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Close Your planet")
                                Text("Your planet").font(.headline).accessibilityAddTraits(.isHeader)
                                Spacer(minLength: 0)
                            }
                            .padding([.top, .horizontal], 10)
                            overviewList(initial: initial, inBook: true)
                                .listStyle(.plain)
                                .scrollContentBackground(.hidden)
                        }
                        .frame(width: stacksOverview ? nil : min(book.size.width * 0.46, 335),
                               height: stacksOverview ? book.size.height * 0.37 : nil)
                        Rectangle().fill(.white.opacity(0.15))
                            .frame(width: stacksOverview ? nil : 1, height: stacksOverview ? 1 : nil)
                            .accessibilityHidden(true)
                        NavigationStack {
                            overviewDestination(overviewPage, planets: planets)
                                .environment(\.pageOnSky, true)
                                .scrollContentBackground(.hidden)
                                .navigationBarTitleDisplayMode(.inline)
                                .toolbarBackground(.hidden, for: .navigationBar)
                        }
                        .id(overviewPage)
                    }
                }
                .background(Color(red: 0.11, green: 0.14, blue: 0.32))
                .clipShape(RoundedRectangle(cornerRadius: 18))
            } else {
                NavigationStack {
                    overviewList(initial: initial)
                        .listStyle(.plain)
                        .scrollContentBackground(.hidden)
                        .background { OrbitPalette.sky.ignoresSafeArea() }
                        .navigationTitle("Your planet")
                        .barStays()
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbarBackground(.hidden, for: .navigationBar)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Close") { showingPlanetOverview = false }
                            }
                        }
                        .navigationDestination(for: PlanetOverviewPage.self) { page in
                            overviewDestination(page, planets: planets)
                                .environment(\.pageOnSky, true)
                                .scrollContentBackground(.hidden)
                                .background { OrbitPalette.sky.ignoresSafeArea() }
                                .navigationBarTitleDisplayMode(.inline)
                                .toolbarBackground(.hidden, for: .navigationBar)
                        }
                }
                .environment(\.colorScheme, .dark)
            }
        }
        .sheet(isPresented: $managingData) {
            SavedDataView(files: journal, cards: cardJournal, imported: $roles, viewed: $savedCards)
        }
        .sheet(isPresented: $showingReadingSettings) {
            ReadingRefreshSettings(roles: savedCards)
        }
        .alert("Planet journal", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK") { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }

    private func overviewList(initial: FirstMoveView.Planet?, inBook: Bool = false) -> some View {
        List {
            Section {
                Group {
                    if let initial {
                        overviewPlanetLabel(initial)
                    } else if savedCards.isEmpty && roles.isEmpty {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("No planet yet")
                                .font(.system(inBook ? .title2 : .largeTitle, design: .serif, weight: .semibold))
                                .accessibilityAddTraits(.isHeader)
                            Text("Your personal journal and device plan are available here.")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 8)
                    }
                }
                .listRowBackground(Color.clear)
            }
            Section("Kept on this device") {
                overviewLink(.readings, inBook: inBook) { Text("Planet readings") }
                overviewLink(.devicePlan, inBook: inBook) { Text("My device plan") }
                overviewLink(.shop, inBook: inBook) { Text("Shop history") }
                overviewLink(.journal, inBook: inBook) { Text("My journal") }
            }
            Section("Copies") {
                overviewLink(.copies, inBook: inBook) { Text("Save or bring in a copy") }
                    .accessibilityIdentifier("planet-overview-copies")
            }
            Section("Sprout") {
                overviewLink(.sprout, inBook: inBook) {
                    LabeledContent("Who answers", value: sproutEntry.menuTitle)
                }
                .accessibilityIdentifier("planet-overview-sprout")
            }
            Section("Game sign-ins") {
                overviewLink(.readingStatus, inBook: inBook) { Text("Reading status") }
                    .accessibilityIdentifier("planet-overview-reading-status")
                    .disabled(clearingSignIn)
            }
            Section("This app") {
                overviewLink(.homeScreen, inBook: inBook) { Text("Home Screen widget") }
                    .accessibilityIdentifier("planet-overview-home-screen")
                overviewLink(.about, inBook: inBook) { Text("About Dear Little Planet") }
                Button("Manage saved data") { managingData = true }
                    .disabled(loading || importing || clearingSignIn)
                    .listRowBackground(Color.clear)
            }
        }
    }

    @ViewBuilder private func overviewLink<Title: View>(_ page: PlanetOverviewPage, inBook: Bool,
                                                        @ViewBuilder title: () -> Title) -> some View {
        if inBook {
            let selected = overviewPage == page
            Button { overviewPage = page } label: {
                HStack(spacing: 8) {
                    title()
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary).accessibilityHidden(true)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .listRowBackground(selected ? Color.white.opacity(0.16) : .clear)
        } else {
            NavigationLink(value: page) {
                title().frame(minHeight: 44, alignment: .leading)
            }
            .listRowBackground(Color.clear)
        }
    }

    @ViewBuilder private func overviewDestination(_ page: PlanetOverviewPage, planets: [FirstMoveView.Planet]) -> some View {
        switch page {
        case .readings:
            GuideRoom {
                if planets.isEmpty { Text("No planet readings have been kept here.").foregroundStyle(.secondary) }
                ForEach(planets, id: \.self) { planet in
                    let source = planet.origin == .planetCard ? cardJournal : journal
                    NavigationLink {
                        SavedPlanetView(role: planet.role, journal: source)
                            .onAppear { recentPlanet = planet }
                    } label: {
                        overviewPlanetLabel(planet)
                    }
                }
            }
            .navigationTitle("Planet readings")
        case .devicePlan:
            PlayPlanView(journal: .device, scope: .personal)
        case .journal:
            journalRoom(planets: planets)
        case .shop:
            HomeShopView(screenshots: ScreenshotButton(planets: planets, files: journal, cards: cardJournal))
        case .copies:
            GuideRoom {
                GuideSection("Save or restore") {
                    NavigationLink("Device plan copies") {
                        PlayPlanFiles(journal: .device, scope: .personal, readings: [], sample: false) { _ in }
                    }
                    ForEach(planets, id: \.self) { planet in
                        let source = planet.origin == .planetCard ? cardJournal : journal
                        NavigationLink {
                            PlanetOverviewCopies(planet: planet, source: source)
                        } label: {
                            overviewPlanetLabel(planet)
                        }
                    }
                }
                GuideSection("Bring in readings") {
                    JournalImportButton(title: importing ? String(localized: "Importing…") : String(localized: "Import progress readings"),
                                        select: importReadings, choosing: $choosingFile, fileKind: .readings)
                        .disabled(loading || importing)
                }
            }
            .navigationTitle("Copies")
        case .sprout:
            GuideRoom {
                Section {
                    Picker("Sprout chat provider", selection: $sproutEntry) {
                        ForEach(SproutEntry.allCases) { provider in Text(provider.menuTitle).tag(provider) }
                    }
                    .accessibilityIdentifier("planet-overview-provider")
                } footer: {
                    Text("Ask Sprout opens this provider from Orbit. Cloud and API chats ask before using your journal.")
                }
            }
            .navigationTitle("Who answers")
        case .readingStatus:
            readingStatus(planets: planets)
        case .homeScreen:
            HomeScreenPlanView()
        case .about:
            JournalAboutView()
        }
    }

    private func readingStatus(planets: [FirstMoveView.Planet], inOrbitPopover: Bool = false) -> some View {
        ReadingStatusView(cards: cardJournal,
            screenshots: ScreenshotButton(planets: planets, files: journal, cards: cardJournal),
            cardOpen: showingCard, cardRevision: orbitReadingRevision,
            openCard: {
                if inOrbitPopover { showingOrbitReadingStatus = false }
                openPlanetCard()
            }, openSettings: {
                if inOrbitPopover { showingOrbitReadingSettings = true }
                else { showingReadingSettings = true }
            })
    }

    private func orbitReadingStatus(planets: [FirstMoveView.Planet]) -> some View {
        Button {
            showingOrbitReadingStatus = true
        } label: {
            Text("Reading status")
                .font(.footnote.weight(.semibold))
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .background(.white.opacity(0.13), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("orbit-reading-status")
        .popover(isPresented: $showingOrbitReadingStatus) {
            NavigationStack {
                readingStatus(planets: planets, inOrbitPopover: true)
                    .barStays()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close") { showingOrbitReadingStatus = false }
                                .accessibilityIdentifier("close-orbit-reading-status")
                        }
                    }
            }
            .frame(idealWidth: 420, idealHeight: 540)
            .sheet(isPresented: $showingOrbitReadingSettings) {
                ReadingRefreshSettings(roles: savedCards)
            }
        }
    }

    private func overviewPlanetLabel(_ planet: FirstMoveView.Planet) -> some View {
        let isCard = planet.origin == .planetCard
        return VStack(alignment: .leading, spacing: 5) {
            PlanetLabel(role: planet.role, journal: isCard ? cardJournal : journal, updating: false)
            Text(isCard ? String(localized: "HoYoLAB Planet Card") : String(localized: "Imported from Files"))
                .font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
        }
    }

    private var bookNavigation: some View {
        HStack(spacing: 4) {
            ForEach(BookRoom.allCases) { room in
                Button {
                    guard bookScreenshotReview == nil else { return }
                    showingCard = false
                    showingPlanetOverview = false
                    selectBookRoom(room)
                } label: {
                    Group {
                        if UIDevice.current.userInterfaceIdiom == .pad {
                            ViewThatFits(in: .horizontal) {
                                Label(room.title, systemImage: room.symbol)
                                Text(room.title)
                                Image(systemName: room.symbol)
                            }
                            .accessibilityLabel(room.title)
                        } else {
                            Label(room.title, systemImage: room.symbol)
                        }
                    }
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(bookRoom == room ? OrbitPalette.honeyInk : .primary)
                        .background(bookRoom == room ? Color.white : .clear, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(room.shortcut, modifiers: .command)
                .accessibilityAddTraits(bookRoom == room ? .isSelected : [])
            }
        }
        .padding(4)
        .background(.white.opacity(0.12), in: Capsule())
    }

    @ViewBuilder
    private func bookPage(planets: [FirstMoveView.Planet], initial: FirstMoveView.Planet?,
                          marketScreenshots: ScreenshotButton, cardInBook: Bool) -> some View {
        switch bookRoom {
        case .today:
            if planets.isEmpty && !loading && errorMessage == nil && !preferOfflineTabletVisit {
                FirstEveningBook(cardInBook: cardInBook) { preferOfflineTabletVisit = true }
            } else {
                FirstMoveView(files: journal, cards: cardJournal, planets: planets, initial: initial,
                              inBook: true, planChanged: { orbitReadingRevision += 1 },
                              openReadingStatus: clearingSignIn ? nil : { orbitDestination = .readingStatus },
                              sharedDraft: todayDraft, adjacentOrbitPlanet: initial)
            }
        case .journal:
            journalRoom(planets: planets) { scope, name, place in
                bookScreenshotReview = .picture(scope: scope, name: name, place: place)
            }
        case .market:
            HomeShopView(screenshots: marketScreenshots)
        case .almanac:
            homeList(planets: planets, initial: initial, inBook: true)
                .sealed()
                .navigationTitle("Almanac")
        }
    }

    private func setPhoneRoom(_ room: BookRoom?) {
        guard orbitDestination == nil, bookScreenshotReview == nil else { return }
        swipedFrom = nil
        if room == .today && savedCards.isEmpty && roles.isEmpty { preferOfflineTabletVisit = true }
        let duration = reduceMotion ? 0.16 : 0.42
        let animation = Animation.easeInOut(duration: duration)
        if !reduceMotion, (phoneRoom == nil) != (room == nil), let phoneOrbitFrame, !phoneOrbitFrame.isEmpty {
            // A stable foreground copy travels while the Orbit list and book exchange places below it.
            let flight = PhonePlanetFlight(orbit: phoneOrbitFrame)
            phonePlanetFlight = flight
            if #available(iOS 17, *) {
                withAnimation(animation) { phoneRoom = room } completion: { finishPhonePlanetFlight(flight.id) }
            } else {
                withAnimation(animation) { phoneRoom = room }
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(duration))
                    finishPhonePlanetFlight(flight.id)
                }
            }
        } else {
            withAnimation(animation) { phoneRoom = room }
        }
        if room == nil {
            orbitReadingRevision += 1
            reloadPictures()
        }
    }

    private func finishPhonePlanetFlight(_ flight: UUID) {
        if phonePlanetFlight?.id == flight { phonePlanetFlight = nil }
    }

    private func selectBookRoom(_ room: BookRoom) {
        guard bookScreenshotReview == nil else { return }
        bookRoomWasOpened = true
        bookRoom = room
    }

    private func phoneBook(room: BookRoom, planets: [FirstMoveView.Planet], initial: FirstMoveView.Planet?) -> some View {
        let edge = RoundedRectangle(cornerRadius: 28)
        let fill = reduceTransparency ? OrbitPalette.night : OrbitPalette.panel
        let bars = swipedFrom ?? room
        // Pages beside the open room stay loaded, and any of them can win the title bar. They all name the open room.
        let title = room.navigationTitle
        return VStack(spacing: 0) {
            TabView(selection: Binding(get: { phoneRoom ?? room }, set: {
                guard $0 != phoneRoom else { return }
                if swipedFrom == nil { swipedFrom = phoneRoom }
                phoneRoom = $0
            })) {
                FirstMoveView(files: journal, cards: cardJournal, planets: planets, initial: initial,
                              inBook: true, openReadingStatus: clearingSignIn ? nil : { orbitDestination = .readingStatus },
                              sharedDraft: todayDraft, showRoomChrome: bars == .today)
                    .navigationTitle(title)
                    .tag(BookRoom.today)
                journalRoom(planets: planets, showChrome: bars == .journal, title: title, query: $phoneJournalQuery)
                    .tag(BookRoom.journal)
                // The phone book already provides an import action in its navigation bar.
                HomeShopView(screenshots: nil, receivesReminders: false,
                             priceBags: NormalSellPriceBags(planets: planets, files: journal, cards: cardJournal),
                             title: title)
                    .tag(BookRoom.market)
                GuideRoom {
                    almanacSections(planets: planets, initial: initial)
                    RoomLink("About Dear Little Planet") { JournalAboutView() }
                }
                .scrollContentBackground(.hidden)
                .navigationTitle(title)
                .accessibilityIdentifier("phone-almanac")
                .tag(BookRoom.almanac)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .task(id: room) {
                guard swipedFrom != nil, (try? await Task.sleep(nanoseconds: 400_000_000)) != nil else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { swipedFrom = nil }
            }
            .scrollContentBackground(.hidden)
            .accessibilityIdentifier("orbit-room-pages")
            .background(fill, in: edge)
            .clipShape(edge)
            .overlay { edge.strokeBorder(.white.opacity(0.25)).allowsHitTesting(false) }
            .padding(.horizontal, 6)
            phoneRoomControls(selected: room)
        }
        .environment(\.colorScheme, .dark)
    }

    private func phoneRoomControls(selected: BookRoom? = nil) -> some View {
        HStack(spacing: 7) {
            compactOrbitRooms(selected: selected)
            phoneBookAsk
        }
        // Like a system tab bar, the dock stops growing before its words break apart. Holding a button shows it large.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .padding(8)
    }

    private var phoneBookAsk: some View {
        Button {
            orbitDestination = .sprout(focusDraft: false)
        } label: {
            let label = HStack(spacing: 4) {
                if let mark = Self.sproutMarkOnDark {
                    Image(uiImage: mark).renderingMode(.original).resizable().scaledToFit()
                        .frame(width: 26, height: 26).accessibilityHidden(true)
                }
                Text("Ask").font(.caption.weight(.semibold)).lineLimit(1).fixedSize()
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 48)
            .foregroundStyle(.white)

            if #available(iOS 26, *), !reduceTransparency {
                label.glassEffect(.regular.tint(OrbitPalette.navigationGlass.opacity(0.35)).interactive())
            } else {
                label.background(reduceTransparency ? OrbitPalette.night : OrbitPalette.navigationGlass.opacity(0.34), in: Capsule())
                    .overlay { Capsule().strokeBorder(.white.opacity(0.34)).allowsHitTesting(false) }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Ask Sprout")
        .accessibilityShowsLargeContentViewer {
            if let mark = Self.sproutMarkOnDark { Image(uiImage: mark).renderingMode(.original) }
            Text("Ask Sprout")
        }
        .keyboardShortcut("k", modifiers: .command)
        .disabled(loading || importing)
    }

    private func phoneBookDock(room: BookRoom, planets: [FirstMoveView.Planet], initial: FirstMoveView.Planet?) -> some View {
        let closeDistance: CGFloat = 72
        return HStack(spacing: 0) {
            Button {
                setPhoneRoom(nil)
            } label: {
                Image("OrbitWorld")
                    .resizable().scaledToFit()
                    .opacity(phonePlanetFlight == nil || reduceMotion ? 1 : 0)
                    .animation(nil, value: phonePlanetFlight?.id)
                    .frame(width: phoneDockPlanetSize, height: phoneDockPlanetSize)
                    .frame(width: phoneDockPlanetTarget, height: phoneDockPlanetTarget)
                    .background(OrbitPalette.sky, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Return to Orbit")
            VStack(alignment: .leading, spacing: 3) {
                if room == .today {
                    Text("Today").font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("today-room-heading")
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                Capsule()
                    .fill(.white.opacity(todayClosePull >= closeDistance ? 0.9 : 0.45))
                    .frame(width: 32, height: 4)
                    .accessibilityHidden(true)
            }
                .frame(maxWidth: .infinity, minHeight: 48, alignment: room == .today ? .leading : .center)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 14)
                    .updating($todayClosePull) { value, state, _ in
                        let drop = value.translation.height
                        state = drop > abs(value.translation.width) ? drop : 0
                    }
                    .onEnded { value in
                        let drop = value.translation.height
                        if drop >= closeDistance && drop > abs(value.translation.width) {
                            setPhoneRoom(nil)
                        }
                    })
            if room == .today {
                optionsMenu(compact: true, reading: initial)
                ScreenshotButton(planets: planets, files: journal, cards: cardJournal)
                    .frame(minWidth: 44, minHeight: 44)
                    .disabled(loading || importing)
            } else {
                Color.clear.frame(width: phoneDockPlanetTarget, height: phoneDockPlanetTarget)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .padding(.horizontal, phoneDockInset)
        .frame(height: phoneDockHeight)
        .foregroundStyle(.white)
        .offset(y: reduceMotion ? 0 : min(todayClosePull * 0.25, 18))
    }

    private func orbitCover(planets: [FirstMoveView.Planet], initial: FirstMoveView.Planet?, bookNavigation: Bool = false,
                            landscapeHeight: CGFloat = 246, landscapeBesideActions: Bool = false,
                            findingPlanetInBook: Bool = false, compactFirstVisit: OrbitFirstVisitShape? = nil,
                            openingHeight: CGFloat? = nil) -> some View {
        let firstEvening = planets.isEmpty && !loading && errorMessage == nil
        let canAskSprout = !loading && !importing
        // At the largest text sizes this card is longer than the screen. A swipe there scrolls to its buttons.
        let pullsOpen = openingHeight != nil && !dynamicTypeSize.isAccessibilitySize
        let reviewingPicture = switch bookScreenshotReview {
        case .picture, .shared: bookNavigation
        case .inbox, nil: false
        }
        return OrbitHomeCover(initial: initial, files: journal, cards: cardJournal, bearing: $orbitBearing,
                       loading: loading, readingRevision: orbitReadingRevision, firstEvening: firstEvening,
                       landscapeHeight: firstEvening && !bookNavigation ? landscapeHeight - 28 : landscapeHeight,
                       landscapeBesideActions: landscapeBesideActions, compactFirstVisit: compactFirstVisit,
                       openingHeight: openingHeight,
                       planetCoordinateSpace: bookNavigation || reduceMotion ? nil : phonePlanetGeometry,
                       hidesPlanetArtwork: !bookNavigation && !reduceMotion && phonePlanetFlight != nil,
                       planetFrameChanged: { frame in
                           guard frame.minX.isFinite, frame.minY.isFinite,
                                 frame.width.isFinite, frame.height.isFinite,
                                 frame.width > 0, frame.height > 0 else { return }
                           if (atHome || phoneOrbitFrame == nil) && phoneOrbitFrame != frame {
                               phoneOrbitFrame = frame
                           }
                       },
                       showVisitCue: canAskSprout && !findingPlanetInBook && !showingCard,
                       integratedSky: bookNavigation,
                       currentToday: bookNavigation && bookRoom == .today,
                       prominentVisitCue: !reviewingPicture,
                       openToday: {
                           if bookNavigation {
                               if bookRoom == .today { todayDraft.revealRouteRevision += 1 }
                               else { selectBookRoom(.today) }
                           }
                           else { setPhoneRoom(.today) }
                       },
                       openMarket: {
                           if bookNavigation { selectBookRoom(.market) }
                           else { setPhoneRoom(.market) }
                       },
                       visitDraft: todayDraft,
                       pullToAsk: !bookNavigation && canAskSprout ? {
                           orbitDestination = .sprout(planet: initial, focusDraft: true)
                       } : nil,
                       openPlace: { scope, name, place in
                           orbitDestination = .place(scope, name, place)
                       }, sourceStatus: {
                           if bookNavigation && !loading && !findingPlanetInBook {
                               HStack(spacing: 6) {
                                   orbitReadingStatus(planets: planets)
                                   if bookRoom == .today {
                                       optionsMenu(compact: true, reading: initial)
                                       ScreenshotButton(planets: planets, files: journal, cards: cardJournal)
                                           .frame(minWidth: 44, minHeight: 44)
                                           .disabled(importing)
                                   }
                               }
                           }
                       }) {
            VStack(spacing: 10) {
                if findingPlanetInBook {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Finding your planet").font(.headline)
                        Text("The game’s page is open in the book. Nothing is kept until you say so.")
                            .font(.subheadline)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 18))
                } else if firstEvening {
                    let welcome = VStack(alignment: .leading, spacing: 8) {
                        if pullsOpen {
                            Capsule().fill(.white.opacity(todayPull >= phoneTodayOpenDistance ? 0.9 : 0.45))
                                .frame(width: 32, height: 4)
                                .frame(maxWidth: .infinity)
                                .accessibilityHidden(true)
                        }
                        Text("Which little world is yours?")
                            .font(.headline)
                            .accessibilityAddTraits(.isHeader)
                        Text("Sign in on the game’s own page to bring your planet here. You can plan, write and look things up without it.")
                            .font(.subheadline)
                        Button(action: openPlanetCard) {
                            OrbitHomeAction(title: String(localized: "Find my planet"), symbol: "link", prominent: !reviewingPicture)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("Open HoYoLAB Planet Card")
                        .disabled(importing || clearingSignIn)
                        let alternatives = dynamicTypeSize.isAccessibilitySize
                            ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
                        alternatives {
                            Button { orbitDestination = .sample } label: {
                                OrbitHomeAction(title: String(localized: "Sample planet"))
                            }
                            .accessibilityIdentifier("Explore a sample planet")
                            .accessibilityHint("Try it offline without signing in.")
                            Button { writingFirstPage = true } label: {
                                OrbitHomeAction(title: String(localized: "Write a page"))
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(12)
                    .background(.white.opacity(0.13), in: RoundedRectangle(cornerRadius: 18))
                    .contentShape(RoundedRectangle(cornerRadius: 18))
                    if pullsOpen {
                        welcome.simultaneousGesture(pullOpenToday(enabled: true))
                    } else {
                        welcome
                    }
                } else if let initial, !bookNavigation || bookRoom != .today {
                    Button { orbitDestination = .reading(initial) } label: {
                        OrbitHomeAction(title: initial.origin == .planetCard ? String(localized: "Open saved Planet Card") : String(localized: "Open imported readings"),
                                        symbol: "doc.text")
                    }
                    .buttonStyle(.plain)
                    .disabled(loading || importing)
                }
                if !showingCard, let cardReceipt, initial == .init(origin: .planetCard, role: cardReceipt.reading.role) {
                    keptCardReceipt(cardReceipt)
                } else if tookBackCard {
                    Text("Planet Card taken back. Your game sign-in is still on this device.")
                        .font(.footnote)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: cardReceipt?.reading.observedAt)
        }
    }

    private func orbitSproutButton(enabled: Bool) -> some View {
        // A List cell can contain independent plain buttons. NavigationLinks share its row activation.
        Button { orbitDestination = .sprout(focusDraft: false) } label: {
            let label = HStack(spacing: 12) {
                if let mark = Self.sproutMarkOnDark {
                    Image(uiImage: mark).renderingMode(.original).resizable().scaledToFit()
                        .frame(width: 42, height: 42).accessibilityHidden(true)
                }
                Text("Ask Sprout").font(.headline)
                Spacer()
                Image(systemName: "arrow.right").accessibilityHidden(true)
            }
            .padding(10).padding(.horizontal, 8)
            .foregroundStyle(.white)

            if #available(iOS 26, *) {
                label.glassEffect(.regular.interactive())
            } else {
                label.background(.white.opacity(0.14), in: Capsule())
            }
        }
        .buttonStyle(.plain)
        .keyboardShortcut("k", modifiers: .command)
        .disabled(!enabled)
        .accessibilityLabel("Ask Sprout")
    }

    private func compactOrbitRooms(selected: BookRoom? = nil) -> some View {
        let shape = RoundedRectangle(cornerRadius: 28)
        let rooms = VStack(spacing: 0) {
            if selected == nil {
                Capsule().fill(.white.opacity(todayPull >= phoneTodayOpenDistance ? 0.9 : 0.45))
                    .frame(width: 32, height: 4).frame(height: 12)
                    .accessibilityHidden(true)
            }
            HStack(spacing: 4) {
                ForEach(BookRoom.allCases) { room in
                    Button {
                        setPhoneRoom(selected == .today && room == .today ? nil : room)
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: room.symbol).accessibilityHidden(true)
                            Text(room.title).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                        }
                        .frame(maxWidth: .infinity, minHeight: 48)
                        // A darker mark keeps the small white label readable. A lighter one does not.
                        .background(selected == room ? OrbitPalette.night.opacity(0.35) : .clear, in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(room.shortcut, modifiers: .command)
                    .accessibilityLabel(room == .journal ? String(localized: "Open my journal") : room.title)
                    .accessibilityShowsLargeContentViewer { Label(room.title, systemImage: room.symbol) }
                    .accessibilityAddTraits(selected == room ? .isSelected : [])
                    .disabled(room == .market ? clearingSignIn : room != .almanac && (loading || importing))
                }
            }
        }
        .padding(4)
        return Group {
            if #available(iOS 26, *), !reduceTransparency {
                rooms.glassEffect(.regular.tint(OrbitPalette.navigationGlass.opacity(0.35)), in: shape)
            } else {
                rooms.background(reduceTransparency ? OrbitPalette.night : OrbitPalette.navigationGlass.opacity(0.34), in: shape)
                    .overlay { shape.strokeBorder(.white.opacity(0.34)).allowsHitTesting(false) }
            }
        }
        .offset(y: reduceMotion ? 0 : -min(todayPull * 0.25, 18))
        .contentShape(Rectangle())
        .simultaneousGesture(pullOpenToday(enabled: selected == nil))
    }

    private func pullOpenToday(enabled: Bool) -> some Gesture {
        DragGesture(minimumDistance: 14)
            .updating($todayPull) { value, state, _ in
                let rise = -value.translation.height
                state = enabled && !loading && !importing && rise > abs(value.translation.width) ? rise : 0
            }
            .onEnded { value in
                let rise = -value.translation.height
                if enabled, !loading, !importing, rise >= phoneTodayOpenDistance, rise > abs(value.translation.width) {
                    setPhoneRoom(.today)
                }
            }
    }

    private func reloadPictures() {
        do {
            guard let inbox = SharedScreenshots.device else { throw CocoaError(.fileNoSuchFile) }
            batches = try inbox.pending()
            sharedPicturesUnavailable = false
        } catch {
            sharedPicturesUnavailable = true
        }
    }

    fileprivate struct PlanetLabel: View {
        let role: PlanetReading.Role
        let journal: DeviceJournal
        let updating: Bool
        @State private var latest: PlanetReading?
        @State private var journalID: UUID?

        var body: some View {
            VStack(alignment: .leading) {
                if let name = latest?.planetName {
                    Text(name).font(.headline)
                    Text("UID \(role.uid) · \(role.serverTitle)").font(.subheadline).foregroundStyle(.secondary)
                } else {
                    Text("Planet \(role.uid)").font(.headline)
                    Text(role.serverTitle).font(.subheadline).foregroundStyle(.secondary)
                }
                if let galaxy = latest?.galaxyName { Text("Galaxy · \(galaxy)").font(.subheadline) }
                if journal.origin == .planetCard, let observed = latest?.observedAt {
                    Text("Observed \(observed.formatted())").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .task(id: updating) {
                guard !updating else { return }
                // The UID remains usable even if the latest card cannot be decoded.
                let id = try? await journal.journalID()
                guard !Task.isCancelled else { return }
                journalID = id
                let reading = try? await journal.latest(for: role)
                if !Task.isCancelled {
                    if latest == nil || (reading?.observedAt ?? .distantPast) >= (latest?.observedAt ?? .distantPast) {
                        latest = reading
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: DeviceJournal.cardDidChange).receive(on: RunLoop.main)) { change in
                guard journal.origin == .planetCard, let update = change.object as? DeviceJournal.CardUpdate,
                      update.scope.role == role, update.scope.journalID == journalID else { return }
                latest = update.readings.first
            }
        }
    }

    private func importReadings(_ result: Result<URL, Error>) {
        importing = true
        Task {
            defer { importing = false }
            do {
                let url = try result.get()
                let receipt = try await journal.importProgress(from: url)
                readingsImported(receipt.all, imported: receipt.imported)
                // Return to the newly imported planet after a successful import from Your planet.
                if showingPlanetOverview { showingPlanetOverview = false }
            }
            catch {
                if (error as NSError).code != NSUserCancelledError {
                    errorMessage = String(localized: "Couldn’t import progress. Choose a Petit Planet readings export containing at least one Planet Card or Chronicle reading.")
                }
            }
        }
    }

    private func readingsImported(_ all: [PlanetReading.Role], imported: Set<PlanetReading.Role>) {
        roles = all
        recentPlanet = imported.count == 1 ? imported.first.map { .init(origin: .files, role: $0) } : nil
        orbitReadingRevision += 1
    }
}

/// Files copied into this app’s shared Documents folder can be opened locally, including offline.
private struct PlanetOverviewCopies: View {
    let planet: FirstMoveView.Planet
    let source: DeviceJournal
    @State private var content: (scope: PlayGoalScope, readings: [PlanetReading])?
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        Group {
            if let content {
                PlayPlanFiles(journal: .device, scope: content.scope, readings: content.readings, sample: false) { _ in }
            } else if failed {
                VStack(spacing: 12) {
                    Text("Couldn’t open this planet’s saved files.")
                    Button("Try again") { attempt += 1 }
                }
                .navigationTitle("Copies")
            } else {
                ProgressView("Opening saved files…")
                    .navigationTitle("Copies")
            }
        }
        .task(id: attempt) {
            failed = false
            do {
                let id = try await source.journalID()
                let readings = try await source.readings(for: planet.role)
                try Task.checkCancellation()
                content = (.init(journalID: id, role: planet.role), readings)
            } catch is CancellationError {
                return
            } catch {
                failed = true
            }
        }
    }
}

struct JournalImportButton: View {
    let title: String
    let select: (Result<URL, Error>) -> Void
    var choosing: Binding<Bool>? = nil
    var fileKind: SharedFileFormat? = nil
    private struct FolderListing: Identifiable {
        let id = UUID()
        let files: [URL]
    }
    @State private var listing: FolderListing?
    @State private var browsing = false
    @State private var browseAfterDismiss = false

    var body: some View {
        Button(title) {
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
            let contents = try? FileManager.default.contentsOfDirectory(at: .documentsDirectory,
                includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
            let files = (contents ?? []).filter { url in
                let suffix = url.pathExtension.lowercased()
                guard suffix == "json" || suffix == fileKind?.filenameExtension,
                      let values = try? url.resourceValues(forKeys: keys) else { return false }
                return values.isRegularFile == true && values.isSymbolicLink != true
            }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            if files.isEmpty { browsing = true } else { listing = FolderListing(files: files) }
        }
        .sheet(item: $listing, onDismiss: {
            if browseAfterDismiss { browseAfterDismiss = false; browsing = true }
        }) { folder in
            NavigationStack {
                List {
                    Button("Browse other locations…") { browseAfterDismiss = true; listing = nil }
                    Section("Journal folder in Files") {
                        ForEach(folder.files, id: \.self) { url in
                            Button(url.lastPathComponent) { listing = nil; select(.success(url)) }
                        }
                    }
                }
                .navigationTitle("Choose a file")
                .barStays()
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { listing = nil } } }
            }
        }
        // The app folder was already offered above. Let Files reopen the player's other location.
        .fileImporter(isPresented: $browsing, allowedContentTypes: [.json] + (fileKind.map { [$0.contentType] } ?? []),
                      onCompletion: select)
        .onChange(of: listing != nil || browsing || browseAfterDismiss) { choosing?.wrappedValue = $0 }
    }
}

private struct SproutJournals: View {
    let planets: [FirstMoveView.Planet]
    let files: DeviceJournal
    let cards: DeviceJournal
    let entry: SproutEntry
    var focusDraftOnOpen = false

    var body: some View {
        GuideRoom {
            NavigationLink("My journal") {
                PlanetChat(scope: .personal, cards: [], goals: .device, entry: entry, focusDraftOnOpen: focusDraftOnOpen)
            }
            GuideSection("Planet journals") {
                ForEach(planets, id: \.self) { planet in
                    let journal = planet.origin == .planetCard ? cards : files
                    NavigationLink {
                        SproutPlanetChat(role: planet.role, journal: journal, entry: entry, focusDraftOnOpen: focusDraftOnOpen)
                    } label: {
                        PlanetJournalView.PlanetLabel(role: planet.role, journal: journal, updating: false)
                    }
                }
            }
        }
        .navigationTitle("Ask Sprout")
    }
}

private struct SproutPlanetChat: View {
    let role: PlanetReading.Role
    let journal: DeviceJournal
    let entry: SproutEntry
    var focusDraftOnOpen = false
    @State private var opened: (PlayGoalScope, [PlanetReading])?
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        Group {
            if let opened {
                PlanetChat(scope: opened.0, cards: opened.1, goals: .device, entry: entry, focusDraftOnOpen: focusDraftOnOpen)
            } else if failed {
                VStack {
                    Text("Couldn’t open this planet.")
                    Button("Try again") { attempt += 1 }
                }
            } else {
                ProgressView("Opening this planet…")
            }
        }
        .task(id: attempt) {
            failed = false
            do {
                let id = try await journal.journalID()
                let readings = try await journal.readings(for: role)
                guard !Task.isCancelled else { return }
                opened = (.init(journalID: id, role: role), readings)
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}

private extension PlayGoal.PackingTarget {
    func bagLabel(for title: String) -> String {
        switch self {
        case .recipe: return String(localized: "Check ingredients for “\(title)”", locale: PlayerLanguage.locale)
        case .gift: return String(localized: "Check the gift for “\(title)”", locale: PlayerLanguage.locale)
        }
    }
}

private struct SharedBagLabel: View {
    let titles: [String]

    var body: some View {
        VStack(alignment: .leading) {
            Text("Check these goals together")
            Text(titles.joined(separator: ", ")).font(.footnote).foregroundStyle(.secondary)
        }
    }
}

private enum SavedGoalAction {
    case edit, visit, ask
    case bag([PlayGoal])

    @MainActor @ViewBuilder
    func destination(for match: SavedGoalMatch, readings: [PlanetReading]) -> some View {
        switch self {
        case .edit:
            PlayPlanView(journal: .device, scope: match.scope, readings: readings, requestedGoalID: match.goal.id)
        case .visit:
            FirstMoveView(goals: .device, scope: match.scope, cards: readings, sample: false, firstGoalID: match.goal.id)
        case .ask:
            PlanetChat(scope: match.scope, cards: readings, goals: .device, savedGoal: match.goal)
        case .bag(let selection):
            RecipeBagView(goalID: match.goal.id, journal: .device, scope: match.scope, sample: false,
                          include: selection.dropFirst().map(\.id), expectedTargets: PlayGoal.packingTargets(for: selection))
        }
    }
}

private struct SavedGoalSearch: View {
    @Environment(\.gameNames) private var gameNames
    let files: DeviceJournal
    let cards: DeviceJournal
    let planets: [FirstMoveView.Planet]
    @State private var query: String
    @State private var sources: [PlayGoalScope: FirstMoveView.Planet] = [:]
    @State private var matches: [SavedGoalMatch]?
    @State private var clues: [SavedClueMatch] = []
    @State private var failed = false

    init(files: DeviceJournal, cards: DeviceJournal, planets: [FirstMoveView.Planet], query: String = "") {
        self.files = files
        self.cards = cards
        self.planets = planets
        _query = State(initialValue: query)
    }

    @ViewBuilder private func destination(for match: SavedGoalMatch, action: SavedGoalAction) -> some View {
        if let planet = sources[match.scope] {
            SavedPlanetView(role: planet.role, journal: planet.origin == .planetCard ? cards : files,
                            request: .goal(match, action))
        } else if match.scope == .personal {
            action.destination(for: match, readings: [])
        }
    }

    var body: some View {
        GuideRoom {
            if failed {
                Text("Couldn’t read your saved plans. Go back and open the search again.")
            } else if let matches {
                if matches.isEmpty && clues.isEmpty {
                    if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("No saved goals yet. Search for a collection clue or add a goal in your play plan.")
                    } else {
                        Text("No matching goals or collection notes. Try fewer words.")
                    }
                }
                if !clues.isEmpty {
                    GuideSection("Collection notes") {
                        ForEach(clues) { match in
                            if let planet = sources[match.scope] {
                                NavigationLink {
                                    SavedPlanetView(role: planet.role, journal: planet.origin == .planetCard ? cards : files,
                                                    request: .notes(match, ask: false))
                                } label: {
                                    clueLabel(match, planet: planet)
                                }
                                NavigationLink("Ask about this clue") {
                                    SavedPlanetView(role: planet.role, journal: planet.origin == .planetCard ? cards : files,
                                                    request: .notes(match, ask: true))
                                }
                                .accessibilityHint(planet.title)
                            }
                        }
                    }
                }
                let bags = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? [:] : SavedGoalMatch.sharedBags(in: matches)
                ForEach(matches) { match in
                    let planet = sources[match.scope]
                    Section {
                        NavigationLink {
                            destination(for: match, action: .edit)
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(planet?.title ?? String(localized: "My device plan")).font(.subheadline).foregroundStyle(.secondary)
                                GoalSummary(goal: match.goal, search: query)
                                if match.goal.completed { Text("Completed").font(.caption.bold()) }
                                if match.goal.isPutAway { Text("Put away").font(.caption.bold()) }
                            }
                        }
                        if let planet, let target = match.goal.packingTarget {
                            if let group = bags[match.id] {
                                NavigationLink {
                                    destination(for: match, action: .bag(group))
                                } label: {
                                    SharedBagLabel(titles: group.map(gameNames.goal))
                                }
                                .accessibilityHint(planet.title)
                            }
                            NavigationLink(target.bagLabel(for: gameNames.goal(match.goal))) {
                                destination(for: match, action: .bag([match.goal]))
                            }
                            .accessibilityHint(planet.title)
                        }
                        if match.goal.isOpen {
                            NavigationLink("Try first in a new visit") {
                                destination(for: match, action: .visit)
                            }
                            .accessibilityHint("\(gameNames.goal(match.goal)) · \(planet?.title ?? String(localized: "My device plan"))")
                        }
                        NavigationLink("Ask about this goal") {
                            destination(for: match, action: .ask)
                        }
                        .accessibilityHint("\(gameNames.goal(match.goal)) · \(planet?.title ?? String(localized: "My device plan"))")
                    }
                }
            } else {
                ProgressView("Opening saved plans…")
            }
        }
        .navigationTitle("Goals and clues")
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: Text("Goal, ingredient, bookmark or clue"))
        .task(id: [query, gameNames.code, String(gameNames.isEmpty)]) {
            do {
                var plans: [PlayGoalScope: FirstMoveView.Planet] = [:]
                for (origin, saved) in Dictionary(grouping: planets, by: \.origin) {
                    let source = origin == .planetCard ? cards : files
                    let id = try await source.journalID()
                    for planet in saved {
                        plans[PlayGoalScope(journalID: id, role: planet.role)] = planet
                    }
                }
                let results = try await PlayGoalJournal.device.findGoals(query, in: Set(plans.keys).union([.personal]), names: gameNames)
                let notes = try await PlayGoalJournal.device.findClues(query, in: Set(plans.keys))
                guard !Task.isCancelled else { return }
                sources = plans
                matches = results
                clues = notes
                failed = false
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }

    private func clueLabel(_ match: SavedClueMatch, planet: FirstMoveView.Planet) -> some View {
        let note = match.latest
        return VStack(alignment: .leading, spacing: 5) {
            Text(planet.title).font(.subheadline).foregroundStyle(.secondary)
            Text(gameNames.note(note)).font(.headline)
            if !note.note.isEmpty { Text(note.note).lineLimit(3) }
            Text("\(note.state.displayTitle) · \(note.category.displayTitle) · \(note.reportedAt.formatted())")
                .font(.footnote).foregroundStyle(.secondary)
            if match.count > 1 { Text("See all \(match.count) matches").font(.subheadline) }
        }
    }
}

/// A wide-screen first visit explains the game page before the player opens it.
private struct FirstEveningBook: View {
    let cardInBook: Bool
    let openDevicePlan: () -> Void
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        GeometryReader { book in
            let wide = book.size.width >= 580 && !textSize.isAccessibilitySize
            let columns = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 24))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: 24))
            ScrollView {
                columns {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("Find your planet").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                        step(1, "Open the game’s page", cardInBook
                            ? "Find my planet opens HoYoLAB beside your planet. Its address stays visible."
                            : "Find my planet opens the game’s page on HoYoLAB. Its address stays visible.")
                        step(2, "Sign in and open your Planet Card", "You enter your sign-in on HoYoLAB.")
                        step(3, "Review the reading", "Check the planet and its details before keeping the reading on this device.")
                        Button("Plan on this device", action: openDevicePlan)
                            .buttonStyle(.bordered)
                            .tint(.white)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: 16) {
                        Text("What stays here").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                        fact("Your readings, pages and pictures stay on this device.")
                        fact("Dear Little Planet has no account of its own.")
                        fact("Sprout can answer on this device when the local model is available. If you choose a cloud provider, the app explains what it shares.")
                        fact("Open Reading status for source controls, or Your planet to manage saved data.")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(22)
            }
        }
    }

    private func step(_ number: Int, _ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(number.formatted())
                .font(.subheadline.monospacedDigit().weight(.semibold))
                .frame(width: 32, height: 32)
                .background(.white.opacity(0.13), in: Circle())
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func fact(_ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: "checkmark").accessibilityHidden(true)
            Text(text)
        }
        .font(.subheadline)
    }
}

/// A single place to check device reading dates and open the source that can refresh each one.
private struct ReadingStatusView: View {
    private struct CardStatus: Identifiable {
        let latest: PlanetReading
        let dates: [PlanetReading.Section: Date]
        var id: PlanetReading.Role { latest.role }
    }

    let cards: DeviceJournal
    let screenshots: ScreenshotButton
    let cardOpen: Bool
    let cardRevision: Int
    let openCard: () -> Void
    let openSettings: () -> Void
    @State private var readings: [CardStatus] = []
    @State private var shop: HomeShopReading?
    @State private var checkIn: WebCheckInReading?
    @State private var cardError = false
    @State private var shopError = false
    @State private var checkInError = false
    @State private var loading = true
    @State private var check = 0
    @ObservedObject private var marketRefresh = ForegroundMarket.shared
    @State private var refreshingMarket = false
    @State private var refreshMessage: String?
    @Environment(\.scenePhase) private var phase
    @AppStorage(BackgroundReadings.openingCardKey) private var allowOpeningCard = false
    @AppStorage(BackgroundReadings.foregroundCardChoiceKey) private var foregroundCardChoice: Bool?

    var body: some View {
        GuideRoom {
            Section {
                if loading && readings.isEmpty { ProgressView() }
                else if cardError { Text("Couldn’t open the saved Planet Cards.") }
                else if readings.isEmpty { Text("No saved Planet Card") }
                ForEach(readings) { card in
                    NavigationLink {
                        SavedPlanetView(role: card.id, journal: cards)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            dateRow(card.latest.planetName ?? String(localized: "Planet \(card.id.uid)"), card.latest.observedAt)
                            ForEach(PlanetReading.Section.allCases, id: \.self) { section in
                                HStack(alignment: .firstTextBaseline) {
                                    Text(section.displayTitle)
                                    Spacer()
                                    Text(card.dates[section]?.formatted(date: .abbreviated, time: .standard) ?? String(localized: "Not recorded"))
                                        .multilineTextAlignment(.trailing)
                                }
                                .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Button("Open HoYoLAB Planet Card", action: openCard)
                if !readings.isEmpty {
                    Button(action: openSettings) {
                        LabeledContent("Foreground Card checks", value: allowOpeningCard ? String(localized: "During use") :
                                          foregroundCardChoice == false ? String(localized: "Off") : String(localized: "Visits and chat"))
                    }
                }
            } header: { GuideHeading("Planet Cards") }
            Section {
                if loading && shop == nil { ProgressView() }
                else if shopError { Text("Couldn’t open the saved market display.") }
                else if let shop {
                    marketRow(String(localized: "Home crop bids"), seen: shop.observedAt, end: shop.endsAt)
                    marketRow(String(localized: "Crop buyer board"), seen: shop.board?.observedAt, end: shop.board?.endsAt)
                    marketRow(String(localized: "Seed board"), seen: shop.seedBoard?.observedAt, end: shop.seedBoard?.endsAt)
                    ForEach(shop.shopShelves) { shelf in
                        marketRow(String(localized: "\(shelf.title(copy: .player)) shelf"), seen: shelf.observedAt, end: shelf.endsAt)
                    }
                } else { Text("No saved market display") }
                if marketRefresh.checking || refreshingMarket {
                    ProgressView("Checking Starmigo…")
                } else if let message = refreshMessage ?? marketRefresh.message {
                    Text(AnswerCardView.playerLine(message)).font(.footnote).foregroundStyle(.secondary)
                }
                Button("Refresh market now") {
                    refreshingMarket = true
                    refreshMessage = nil
                    Task { @MainActor in
                        refreshMessage = await marketRefresh.refreshNow()
                        refreshingMarket = false
                        check += 1
                    }
                }
                .disabled(loading || refreshingMarket || marketRefresh.checking)
                NavigationLink("Open Starmigo market") { HomeShopView(screenshots: screenshots) }
            } header: { GuideHeading("Starmigo market") } footer: {
                Text("The shop display has no planet identifier. Compare home and away prices only while both periods are open.")
            }
            Section {
                if loading && checkIn == nil { ProgressView() }
                else if checkInError { Text("Couldn’t open the saved web check-in.") }
                else { dateRow(String(localized: "Reward status"), checkIn?.observedAt) }
                NavigationLink("Open web check-in rewards") { WebCheckInView() }
            } header: { GuideHeading("HoYoLAB web check-in") }
            Section {
                Button("Check saved readings") { check += 1 }.disabled(loading)
                Button("Reading refresh settings", action: openSettings)
            } footer: {
                Text("These dates describe saved observations. Open the source to check sign-in and obtain a new reading.")
            }
        }
        .navigationTitle("Reading status")
        .task(id: check) { await reload() }
        .onChange(of: phase) { value in if value == .active { check += 1 } }
        .onChange(of: cardOpen) { value in if !value { check += 1 } }
        .onChange(of: cardRevision) { _ in check += 1 }
        .onChange(of: marketRefresh.saved) { _ in check += 1 }
        .onChange(of: marketRefresh.checking) { value in
            if value && !refreshingMarket { refreshMessage = nil }
        }
    }

    private func dateRow(_ title: String, _ seen: Date?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            ReadingTime(seen: seen)
        }
    }

    private func marketRow(_ title: String, seen: Date?, end: Date?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            dateRow(title, seen)
            if let seen {
                let now = Date.now
                let transitions = [seen, end].compactMap { $0 }.filter { $0 > now }.sorted()
                TimelineView(.explicit([now] + transitions)) { context in
                    if seen <= context.date {
                        if let end {
                            let time = end.formatted()
                            Text(end <= context.date ? String(localized: "Expired \(time)") : String(localized: "Recorded until \(time)"))
                        } else { Text("Period unknown") }
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @MainActor private func reload() async {
        loading = true
        defer { loading = false }
        do {
            var latest: [CardStatus] = []
            for role in try await cards.roles() {
                let history = try await cards.readings(for: role)
                guard let reading = history.first else { continue }
                var dates: [PlanetReading.Section: Date] = [:]
                for section in PlanetReading.Section.allCases {
                    dates[section] = history.first(where: section.isPresent(in:))?.observedAt
                }
                latest.append(CardStatus(latest: reading, dates: dates))
            }
            guard !Task.isCancelled else { return }
            readings = latest.sorted { $0.latest.observedAt > $1.latest.observedAt }
            cardError = false
        } catch { cardError = true }
        do { shop = try await HomeShopJournal.appDisplay.read(); shopError = false }
        catch { shopError = true }
        do { checkIn = try await WebCheckInJournal.device.read(); checkInError = false }
        catch { checkInError = true }
    }
}

/// A saved observation date and how old it is. Market validity remains a separate time.
private struct ReadingTime: View {
    let seen: Date?
    @Environment(\.calendar) private var calendar

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let seen {
                let now = Date.now
                let recentUntil = seen.addingTimeInterval(5 * 60)
                let dayEnd = calendar.dateInterval(of: .day, for: seen)?.end
                let transitions = [seen, recentUntil, dayEnd].compactMap { $0 }.filter { $0 > now }.sorted()
                TimelineView(.explicit([now] + transitions)) { context in
                    if seen > context.date {
                        status(String(localized: "Check the clock"), symbol: "clock.badge.exclamationmark")
                    } else if context.date < recentUntil {
                        status(String(localized: "Just now"), symbol: "circle.fill")
                    } else if calendar.isDate(context.date, inSameDayAs: seen) {
                        status(String(localized: "Earlier today"), symbol: "circle.lefthalf.filled")
                    } else {
                        status(String(localized: "Older reading"), symbol: "circle")
                    }
                }
                Text(seen.formatted(date: .abbreviated, time: .standard))
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                status(String(localized: "No saved reading"), symbol: "circle.dashed")
            }
        }
    }

    private func status(_ text: String, symbol: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.caption2).accessibilityHidden(true)
            Text(text)
        }
        .font(.subheadline).foregroundStyle(.secondary)
    }
}

private struct SavedPlanetView: View {
    enum Request {
        case goal(SavedGoalMatch, SavedGoalAction)
        case notes(SavedClueMatch, ask: Bool)
    }

    let role: PlanetReading.Role
    let journal: DeviceJournal
    var request: Request?
    @State private var saved: (id: UUID, cards: [PlanetReading])?
    @State private var failed = false

    var body: some View {
        Group {
            if let saved {
                if let request {
                    let scope = PlayGoalScope(journalID: saved.id, role: role)
                    switch request {
                    case let .goal(match, action) where match.scope == scope && !saved.cards.isEmpty:
                        action.destination(for: match, readings: saved.cards)
                    case let .notes(match, ask) where match.scope == scope && !saved.cards.isEmpty:
                        if ask {
                            PlanetChat(scope: scope, cards: saved.cards, goals: .device, clue: match.search)
                        } else {
                            CollectionNotesView(journal: .device, scope: scope, search: match.search)
                        }
                    default:
                        Text("This planet is no longer saved here.")
                    }
                } else {
                    PlanetTimeline(cards: saved.cards, goals: .device, journalID: saved.id,
                                   cardJournal: journal.origin == .planetCard ? journal : nil,
                                   cardsChanged: { cards in self.saved = (saved.id, cards) })
                }
            } else if failed { Text("Couldn’t read this planet’s history.") }
            else { ProgressView() }
        }
        // The ground is there while the history loads, so the page does not change colour when its list arrives.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .guideRoomGround()
        .navigationTitle(saved?.cards.first?.planetName ?? String(localized: "Planet \(role.uid)", locale: PlayerLanguage.locale))
        .toolbar {
            if let saved, request == nil {
                ScreenshotButton(scope: PlayGoalScope(journalID: saved.id, role: role),
                                 name: saved.cards.first?.planetName)
            }
        }
        .task(id: role) {
            do {
                let id = try await journal.journalID()
                let cards = try await journal.readings(for: role)
                guard !Task.isCancelled else { return }
                if saved?.id != id || (cards.first?.observedAt ?? .distantPast) >= (saved?.cards.first?.observedAt ?? .distantPast) {
                    saved = (id, cards)
                }
            }
            catch { failed = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: DeviceJournal.cardDidChange).receive(on: RunLoop.main)) { change in
            guard journal.origin == .planetCard, let update = change.object as? DeviceJournal.CardUpdate,
                  update.scope.role == role, let id = update.scope.journalID,
                  saved == nil || saved?.id == id else { return }
            saved = (id, update.readings)
        }
    }
}

private struct SamplePlanetView: View {
    var exitSample: ((FirstMoveView.SampleExit) -> Void)?
    @State private var goals = PlayGoalJournal()
    @State private var journalID = UUID()

    private static func localized(_ card: PlanetReading) -> PlanetReading {
        switch card.source {
        case "Sample Planet Card": card.named(source: String(localized: "Sample Planet Card"))
        case "Sample Chronicle": card.named(source: String(localized: "Sample Chronicle"))
        default: card
        }
    }

    var body: some View {
        Group {
            if let url = Bundle.main.url(forResource: "progress", withExtension: "json"),
               let bytes = try? Data(contentsOf: url), let cards = try? JSONDecoder().decode([PlanetReading].self, from: bytes) {
                PlanetTimeline(cards: cards.map(Self.localized).sorted { $0.observedAt > $1.observedAt }, goals: goals, journalID: journalID,
                               sample: true, exitSample: exitSample)
            } else { Text("Sample readings are unavailable.") }
        }
        .navigationTitle(String(localized: "Sample planet"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(OrbitPalette.night, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .environment(\.colorScheme, .dark)
    }
}

private struct PlanetTimeline: View {
    @Environment(\.gameNames) private var gameNames
    @Environment(\.dynamicTypeSize) private var textSize
    let cards: [PlanetReading]
    let goals: PlayGoalJournal
    let journalID: UUID
    var sample = false
    var cardJournal: DeviceJournal?
    var cardsChanged: (([PlanetReading]) -> Void)?
    var exitSample: ((FirstMoveView.SampleExit) -> Void)?
    @State private var plan: PlayGoals?
    @State private var focus: CollectionFocus = .nearestFinish
    @State private var showingCatchUp = false

    var body: some View {
        GuideRoom(plain: sample) {
            let agenda = plan?.agenda()
            if sample, let role = cards.first?.role {
                VStack(alignment: .leading, spacing: 10) {
                    let greeting = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                        : AnyLayout(HStackLayout(spacing: 12))
                    greeting {
                        Image("OrbitWorld").resizable().scaledToFit().frame(width: 76, height: 76)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Dear sample planet,").font(.system(.title2, design: .serif, weight: .semibold))
                                .fixedSize(horizontal: false, vertical: true)
                            Text("Practice with made-up readings. Your changes stay in this temporary visit.")
                                .font(.subheadline).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    NavigationLink {
                        FirstMoveView(goals: goals, scope: .init(journalID: journalID, role: role), cards: cards,
                                      sample: true, exitSample: exitSample)
                    } label: {
                        OrbitHomeAction(title: String(localized: "What fits into 15 minutes?"), prominent: true)
                    }
                    .buttonStyle(.plain)
                }
                .padding(14)
                .background(OrbitPalette.panel, in: RoundedRectangle(cornerRadius: 18))
                .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(.white.opacity(0.25)).allowsHitTesting(false) }
                .listRowBackground(Color.clear).listRowSeparator(.hidden)
                NavigationLink {
                    GoalShoppingView(journal: goals, scope: .init(journalID: journalID, role: role), sample: true) { self.plan = $0 }
                } label: { GuideLinkLabel("Shopping list", symbol: "basket") }
            }
            if let plan, let agenda, let nextGoal = agenda.selected.first {
                GuideSection("Your next goal") {
                    Text(gameNames.goal(nextGoal)).font(.headline)
                    if let bookmark = nextGoal.bookmark { Text("Where I left it · \(bookmark.text)") }
                    if let note = nextGoal.note { Text(note) }
                    if let minutes = nextGoal.minutes {
                        Text("Your priority \(nextGoal.priority)/5 · \(minutes) min")
                    } else {
                        Text("Your priority \(nextGoal.priority)/5")
                    }
                    if let gift = nextGoal.giftVisit { Text(gameNames.playerPackingNote(gift)) }
                }
                if let packing = agenda.packingGoals.first, let role = cards.first?.role {
                    GuideSection("Pack for this visit") {
                        if packing.id != nextGoal.id { Text(gameNames.goal(packing)).font(.headline) }
                        Text(plan.packRecipes(agenda.recipeOrders, giftGoals: agenda.giftGoals, names: gameNames).playerNextAction)
                        RecipeIngredientLink(agenda: agenda, journal: goals, scope: .init(journalID: journalID, role: role),
                                             sample: sample) { self.plan = $0 }
                    }
                }
            }
            if let role = cards.first?.role, let checklist = plan?.checklist {
                GuideSection("Your checklist") {
                    ChecklistMove(journal: goals, scope: .init(journalID: journalID, role: role),
                                  checklist: checklist, sample: sample) { self.plan = $0 }
                        .id(checklist.savedAt)
                }
            }
            let progress = cards.first.flatMap { OmnidexProgress(for: $0.role, in: cards) }
            let category = progress?.unfinished(focus).first
            if let role = cards.first?.role, let plan {
                WantedMove(focus: category, plan: plan, journal: goals, scope: .init(journalID: journalID, role: role),
                           sample: sample, leading: true) { self.plan = $0 }
            }
            if let role = cards.first?.role, let progress {
                Section {
                    if let visit = category {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Open \(CollectionVisit.displayCategory(visit.category)) in your Omnidex").font(.headline)
                            Text("\(visit.collected) of \(visit.total) recorded · \(focus.playerTitle)")
                            Text("\(visit.source) · \(visit.observedAt.formatted())")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        CollectionVisitLink(categoryName: visit.category, journal: goals, scope: .init(journalID: journalID, role: role),
                                            sample: sample)
                    }
                    NavigationLink("View Omnidex progress") {
                        OmnidexView(progress: progress, focus: $focus, journal: goals,
                                     scope: .init(journalID: journalID, role: role), readings: cards, sample: sample)
                    }
                } header: { GuideHeading("Collection visit") }
            }
            if !sample, let role = cards.first?.role {
                NavigationLink("What should I do first?") {
                    FirstMoveView(goals: goals, scope: .init(journalID: journalID, role: role), cards: cards,
                                  sample: sample, cardJournal: cardJournal, cardsChanged: cardsChanged)
                }
            }
            if cards.count >= 2, let progress = try? PlanetProgress(earlier: cards[1], latest: cards[0]) {
                Section {
                    CounterChanges(progress: progress)
                } header: {
                    GuideHeading(progress.comparisonNote == nil ? String(localized: "Since the previous reading") : String(localized: "Reading differences"))
                } footer: {
                    Text("\(progress.earlier.source) · \(progress.earlier.observedAt.formatted())\n\(progress.latest.source) · \(progress.latest.observedAt.formatted())")
                }
            }
            GuideSection("Saved readings") {
                if let cardJournal, let role = cards.first?.role, let cardsChanged {
                    RefreshPlanetCardButton(journal: cardJournal, role: role, changed: cardsChanged)
                }
                if !cards.isEmpty {
                    Button("What changed since I last played?") { showingCatchUp = true }
                }
                ForEach(cards.indices.prefix(3), id: \.self) { index in
                    let card = cards[index]
                    NavigationLink {
                        SavedReadingView(card: card, timeline: cards)
                    } label: {
                        ReadingLabel(card: card)
                    }
                }
                if cards.count > 1 {
                    NavigationLink("Browse all readings (\(cards.count))") { ReadingBrowser(cards: cards) }
                }
            }
            if let role = cards.first?.role {
                PlanetPages(cards: cards, goals: goals, scope: .init(journalID: journalID, role: role), sample: sample,
                            plan: plan) { self.plan = $0 }
            }
        }
        .scrollContentBackground(sample ? .hidden : .automatic)
        .background { if sample { OrbitPalette.sky.overlay(OrbitPalette.panel).ignoresSafeArea() } }
        .tint(sample ? OrbitPalette.paper : nil)
        .sheet(isPresented: $showingCatchUp) {
            if let role = cards.first?.role {
                PlanetQuestions(scope: .init(journalID: journalID, role: role), cards: cards, goals: goals,
                                sample: sample, directQuestion: "get_returning_player_brief")
            }
        }
        .task {
            guard let role = cards.first?.role else { return }
            plan = try? await goals.read(.init(journalID: journalID, role: role))
            focus = plan?.collectionFocus ?? .nearestFinish
        }
    }

}

/// What a planet's page leads to, under the Almanac's headings. Each group is a view of its own, so that opening
/// the page doesn't have to work out one enormous list type at once.
private struct PlanetPages: View {
    let cards: [PlanetReading]
    let goals: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    let plan: PlayGoals?
    let changed: (PlayGoals) -> Void

    var body: some View {
        PlanetFirstPages(cards: cards, goals: goals, scope: scope, sample: sample)
        PlanetNeighborPages(cards: cards, goals: goals, scope: scope, sample: sample, plan: plan, changed: changed)
        TonightLinks(context: TonightContext(journal: goals, scope: scope, sample: sample, readings: cards))
        PlanetCookingPages(cards: cards, goals: goals, scope: scope, sample: sample)
        PlanetGrowingPages(cards: cards, goals: goals, scope: scope, sample: sample)
        // The practice planet has no shop, furniture or clothing tables of its own.
        if !sample {
            GuideSection("Shop and make") {
                NavigationLink("Where do I buy it?") { ShopGuideView(journal: goals, scope: scope) }
                NavigationLink("Make it mine") { MakeItMineView(journal: goals, scope: scope) }
            }
        }
    }
}

private struct PlanetFirstPages: View {
    let cards: [PlanetReading]
    let goals: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool

    var body: some View {
        Section {
            NavigationLink("Ask about this planet") {
                PlanetQuestions(scope: scope, cards: cards, goals: goals, sample: sample)
            }
            NavigationLink("Chat on this device") { PlanetChat(scope: scope, cards: cards, goals: goals, sample: sample) }
            NavigationLink("Plan this planet visit") {
                PlayPlanView(journal: goals, scope: scope, sample: sample, readings: cards)
            }
            NavigationLink("Crop bag") { CropBagView(journal: goals, scope: scope, sample: sample) }
            NavigationLink("Game guides") { GameGuidesView(journal: goals, scope: scope, sample: sample) }
            NavigationLink("What can I catch?") { CatchGuideView(journal: goals, scope: scope, sample: sample) }
            NavigationLink("Memos and unlocks") { MemoGuideView(journal: goals, scope: scope, sample: sample) }
        }
    }
}

private struct PlanetNeighborPages: View {
    @Environment(\.gameNames) private var gameNames
    let cards: [PlanetReading]
    let goals: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    let plan: PlayGoals?
    let changed: (PlayGoals) -> Void

    var body: some View {
        GuideSection("Neighbors") {
            if let card = cards.first(where: { $0.roster != nil }), let roster = card.roster {
                NavigationLink("Resident roster") { residents(card: card, roster: roster) }
                if let plan, !roster.names.isEmpty {
                    NeighborVisitMove(card: card, plan: plan, journal: goals, scope: scope, changed: changed)
                }
            }
            NavigationLink("Neighbor chats") {
                NeighborChatsView(journal: goals, scope: scope, card: cards.first { $0.roster != nil })
            }
            NavigationLink("Neighbor requests") { NeighborRequestsView(journal: goals, scope: scope, sample: sample) }
        }
    }

    private func residents(card: PlanetReading, roster: ResidentRoster) -> some View {
        GuideRoom {
            Section {
                ForEach(roster.names, id: \.self) { name in
                    NavigationLink(roster.label(for: name, names: gameNames, copy: .player)) {
                        NeighborGuideView(journal: goals, scope: scope,
                                          sample: sample, initialName: name, rosterCard: card, readings: cards)
                    }
                }
                let coverage = roster.coverage(copy: .player)
                if !coverage.isEmpty { Text(coverage).foregroundStyle(.secondary) }
            } header: { GuideHeading("Listed on this card") } footer: {
                Text("\(card.source) · \(card.observedAt.formatted())")
            }
            if let change = RosterComparison(for: card.role, in: cards) {
                GuideSection("Since the previous resident list") { Text(change.report(names: gameNames, copy: .player)).textSelection(.enabled) }
            }
            NavigationLink("Plan Neighbor visits") {
                NeighborRoundView(card: card, journal: goals, scope: scope,
                                  sample: sample)
            }
            NavigationLink("Resident birthdays") {
                ResidentBirthdayView(card: card, journal: goals, scope: scope,
                                     sample: sample)
            }
        }.navigationTitle("Resident roster")
    }
}

private struct PlanetCookingPages: View {
    let cards: [PlanetReading]
    let goals: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool

    var body: some View {
        GuideSection("Cook and give") {
            if !sample {
                NavigationLink("Quick gifts") { EasyGiftGuideView(journal: goals, scope: scope) }
            }
            NavigationLink("Recipe guide for this planet") { RecipeGuideView(journal: goals, scope: scope, sample: sample) }
            NavigationLink("Neighbor gift guide") {
                NeighborGuideView(journal: goals, scope: scope, sample: sample,
                                  rosterCard: cards.first { $0.roster != nil }, readings: cards)
            }
            NavigationLink("Who would like this?") {
                GiftFinderView(journal: goals, scope: scope, sample: sample, readings: cards).id(scope.role)
            }
        }
    }
}

private struct PlanetGrowingPages: View {
    let cards: [PlanetReading]
    let goals: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool

    var body: some View {
        GuideSection("Grow") {
            NavigationLink("What should I plant?") {
                PlantingView(journal: goals, scope: scope, sample: sample).id(scope.role)
            }
            NavigationLink("Crop care") { CropCareView(journal: goals, scope: scope, sample: sample) }
            NavigationLink("Luca Arbor rewards and costs") { ArborView(readings: cards, role: scope.role) }
        }
        GuideSection("This season") {
            NavigationLink("Daily tasks") { DailyGuideView(journal: goals, scope: scope, sample: sample) }
            NavigationLink("Season of Snowfall") { SnowfallView(journal: goals, scope: scope, sample: sample) }
        }
    }
}

private struct CounterChanges: View {
    let progress: PlanetProgress

    var body: some View {
        if progress.changes.isEmpty {
            Text(progress.comparable.isEmpty ? String(localized: "No counters appeared in both readings.") : String(localized: "The comparable counters stayed the same."))
        }
        if let note = progress.playerComparisonNote { Text(note).font(.footnote).foregroundStyle(.secondary) }
        ForEach(progress.changes, id: \.field) { change in
            LabeledContent(PlanetReading.displayCounterLabel(change.field), value: "\(change.before) → \(change.after)")
        }
        if let labels = progress.recordCardProgressComparison {
            LabeledContent("Record card · Omnidex progress", value: labels)
        }
        let unfinished = progress.unchangedUnfinished
        if !unfinished.isEmpty {
            DisclosureGroup("Unfinished collections with the same count") {
                ForEach(unfinished, id: \.category) { visit in
                    LabeledContent(CollectionVisit.displayCategory(visit.category),
                                           value: String(localized: "\(visit.collected) of \(visit.total)", locale: PlayerLanguage.locale))
                }
                Text("Both readings show these counts. They can’t tell what you played in between.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

private struct ReadingLabel: View {
    let card: PlanetReading

    var body: some View {
        VStack(alignment: .leading) {
            Text(card.source)
            Text(card.observedAt.formatted(date: .abbreviated, time: .standard))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Browse the open planet's newest-first history or pick the other end of a comparison.
private struct ReadingBrowser: View {
    let cards: [PlanetReading]
    var comparing: PlanetReading?
    @State private var source: String?
    @State private var day: Date?
    @Environment(\.calendar) private var calendar

    var body: some View {
        let candidates = cards.indices.filter { cards[$0] != comparing }
        let sources = Set(candidates.map { cards[$0].source }).sorted()
        let matching = candidates.filter { source == nil || cards[$0].source == source }
        let visible = matching.filter { index in
            day.map { calendar.isDate(cards[index].observedAt, inSameDayAs: $0) } ?? true
        }
        GuideRoom {
            if let comparing {
                GuideSection("Compare with") { ReadingLabel(card: comparing) }
            }
            Section {
                if sources.count > 1 {
                    Picker("Reading source", selection: $source) {
                        Text("All sources").tag(nil as String?)
                        ForEach(sources, id: \.self) { Text($0).tag(Optional($0)) }
                    }
                }
                if let selectedDay = day {
                    // SwiftUI can still read the outgoing picker after “Show all dates” clears the filter.
                    DatePicker("Reading day", selection: Binding(get: { selectedDay }, set: { day = $0 }),
                               displayedComponents: .date)
                    Button("Show all dates") { day = nil }
                } else if let first = matching.first {
                    Button("Filter by day") { day = cards[first].observedAt }
                }
            }
            GuideSection("Readings (\(visible.count))", figures: true) {
                if visible.isEmpty {
                    Text("No readings match. Try another day or show all dates.")
                }
                ForEach(visible, id: \.self) { index in
                    let card = cards[index]
                    NavigationLink {
                        if let comparing {
                            let older = card.observedAt < comparing.observedAt
                            if let progress = try? PlanetProgress(earlier: older ? card : comparing,
                                                                  latest: older ? comparing : card) {
                                ReadingComparisonView(progress: progress)
                            } else {
                                Text("Choose two readings from the same planet.")
                            }
                        } else {
                            SavedReadingView(card: card, timeline: cards)
                        }
                    } label: {
                        ReadingLabel(card: card)
                    }
                }
            }
        }
        .navigationTitle(comparing == nil ? String(localized: "Saved readings") : String(localized: "Choose another reading"))
    }
}

private struct SavedReadingView: View {
    @Environment(\.gameNames) private var gameNames
    let card: PlanetReading
    var timeline: [PlanetReading] = []

    var body: some View {
        GuideRoom {
            Text(card.observedAt.formatted())
            if let latest = timeline.first, latest != card,
               let progress = try? PlanetProgress(earlier: card, latest: latest) {
                NavigationLink("Compare with latest reading") {
                    ReadingComparisonView(progress: progress)
                }
                if card.source != latest.source,
                   let newer = timeline.first(where: { $0.source == card.source && $0.observedAt > card.observedAt }),
                   let same = try? PlanetProgress(earlier: card, latest: newer) {
                    NavigationLink("Compare with latest from \(card.source)") {
                        ReadingComparisonView(progress: same)
                    }
                }
            }
            if timeline.count > 1 {
                NavigationLink("Compare with another reading") { ReadingBrowser(cards: timeline, comparing: card) }
            }
            if card.planetName != nil || card.galaxyName != nil {
                GuideSection("At this reading") { ProfileNameRows(reading: card) }
            }
            ProfileActivitySection(activity: card.activity)
            if let progress = card.recordCardOmnidexProgress {
                LabeledContent("Record card · Omnidex progress", value: progress)
            }
            if card.emptyCategoryList { Text(OmnidexProgress.emptyListNotice) }
            if let roster = card.roster {
                GuideSection("Neighbors listed at this reading") {
                    ForEach(roster.names, id: \.self) { name in Text(roster.label(for: name, names: gameNames, copy: .player)) }
                    let coverage = roster.coverage(copy: .player)
                    if !coverage.isEmpty { Text(coverage).foregroundStyle(.secondary) }
                }
            }
            ForEach(card.counters.keys.sorted(), id: \.self) { key in
                LabeledContent(PlanetReading.displayCounterLabel(key), value: String(card.counters[key, default: 0]))
            }
        }.navigationTitle(card.source)
    }
}

private struct ReadingComparisonView: View {
    let progress: PlanetProgress

    var body: some View {
        GuideRoom {
            GuideSection("Compared readings") {
                NavigationLink {
                    SavedReadingView(card: progress.earlier)
                } label: {
                    LabeledContent("From", value: "\(progress.earlier.source) · \(progress.earlier.observedAt.formatted())")
                }
                NavigationLink {
                    SavedReadingView(card: progress.latest)
                } label: {
                    LabeledContent("To", value: "\(progress.latest.source) · \(progress.latest.observedAt.formatted())")
                }
            }
            GuideSection("Changed counters") {
                CounterChanges(progress: progress)
            }
            if !progress.onlyInEarlier.isEmpty || !progress.onlyInLatest.isEmpty {
                Section {
                    counterList(String(localized: "Only in the earlier reading"), fields: progress.onlyInEarlier)
                    counterList(String(localized: "Only in the latest reading"), fields: progress.onlyInLatest)
                } footer: { Text("Each source can report different counters. A missing count is unknown.") }
            }
        }
        .navigationTitle("Reading changes")
    }

    @ViewBuilder private func counterList(_ title: String, fields: [String]) -> some View {
        if !fields.isEmpty {
            DisclosureGroup(title) {
                ForEach(fields, id: \.self) { Text(PlanetReading.displayCounterLabel($0)) }
            }
        }
    }
}

/// Keep the latest correction beside the suggestion, even after the last stop disappears.
struct NeighborVisitMove: View {
    @Environment(\.gameNames) private var gameNames
    let card: PlanetReading
    let plan: PlayGoals
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    var lowestFavorFirst = false
    let changed: (PlayGoals) -> Void
    @State private var marked: String?
    @State private var saving = false

    var body: some View {
        TimelineView(.everyMinute) { clock in
            if let round = NeighborRound(card: card, reports: plan.visits, goals: plan.goals, now: clock.date,
                                         lowestFavorFirst: lowestFavorFirst) {
                VStack(alignment: .leading, spacing: 6) {
                    if let marked, let previous = round.stops.first(where: { $0.name == marked && $0.visitedToday }) {
                        Text("Visited today · \(gameNames.neighbor(named: previous.name))").font(.subheadline)
                        NeighborVisitButton(stop: previous, journal: journal, scope: scope, saving: $saving) { plan in
                            self.marked = nil
                            changed(plan)
                        }
                    }
                    if let next = round.additionalStop {
                        Text("Visit \(gameNames.neighbor(named: next.name))").font(.headline)
                        if lowestFavorFirst {
                            Text(card.roster?.favorLevel(for: next.name).map { String(localized: "Recorded favor · \($0)", locale: PlayerLanguage.locale) } ?? String(localized: "Favor unknown"))
                                .font(.subheadline)
                        }
                        Text(next.lastVisit.map { String(localized: "Last reported visit: \($0.displayDate)", locale: PlayerLanguage.locale) } ?? String(localized: "No visit recorded"))
                        Text("\(card.source) · \(card.observedAt.formatted()) · Time needed unknown")
                            .font(.footnote).foregroundStyle(.secondary)
                        NeighborVisitButton(stop: next, journal: journal, scope: scope, saving: $saving) { plan in
                            marked = next.name
                            changed(plan)
                        }
                    } else if round.next == nil {
                        Text(round.advice(names: gameNames, copy: .player)).font(.subheadline)
                    } else {
                        Text("The remaining stops have goals in your play plan.").font(.subheadline)
                    }
                }
            }
        }
    }
}

/// The birthday calendar, suggestions and ordinary round change the same device-day report.
struct NeighborVisitButton: View {
    @Environment(\.gameNames) private var gameNames
    let stop: NeighborRound.Stop
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    @Binding var saving: Bool
    let changed: (PlayGoals) -> Void
    @State private var failed = false

    var body: some View {
        Button(stop.visitedToday ? String(localized: "Undo today’s visit") : String(localized: "Mark visited today")) {
            saving = true
            Task { @MainActor in
                defer { saving = false }
                do {
                    changed(try await journal.setVisited(!stop.visitedToday, name: stop.name, in: scope))
                } catch { failed = true }
            }
        }
        .buttonStyle(.borderless)
        .disabled(saving)
        .accessibilityLabel(stop.visitedToday ? String(localized: "Undo today’s visit to \(gameNames.neighbor(named: stop.name))", locale: PlayerLanguage.locale) : String(localized: "Mark \(gameNames.neighbor(named: stop.name)) visited today", locale: PlayerLanguage.locale))
        .alert("Couldn’t save the visit. Try again.", isPresented: $failed) { Button("OK") {} }
    }
}

/// Today's visit can keep the player's own words. Undoing the visit removes them with it.
struct NeighborVisitNoteButton: View {
    let stop: NeighborRound.Stop
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    @Binding var saving: Bool
    let changed: (PlayGoals) -> Void
    @State private var editing = false
    @State private var words = ""
    @State private var failed = false

    private var todaysNote: String? {
        guard let visit = stop.lastNote, Calendar.current.isDateInToday(visit.reportedAt) else { return nil }
        return visit.note
    }

    var body: some View {
        Button(todaysNote == nil ? String(localized: "Add a note to today’s visit") : String(localized: "Edit today’s note")) {
            words = todaysNote ?? ""
            editing = true
        }
        .buttonStyle(.borderless)
        .disabled(saving)
        .accessibilityIdentifier("visit-note-" + stop.name)
        .alert("Note for \(stop.name)", isPresented: $editing) {
            TextField("What you want to remember", text: $words)
            Button("Save") { save() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Kept with today’s visit on this device. Sprout can read it later. Leave it empty to remove the note.")
        }
        .alert("Couldn’t save the note. Keep it under \(ReportedVisit.noteLimit) characters and try again.", isPresented: $failed) {
            Button("OK") {}
        }
    }

    private func save() {
        saving = true
        Task { @MainActor in
            defer { saving = false }
            do { changed(try await journal.setVisitNote(words, name: stop.name, in: scope)) }
            catch { failed = true }
        }
    }
}

struct NeighborRoundView: View {
    @Environment(\.gameNames) private var gameNames
    @State private var localOrder = false
    let card: PlanetReading
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    var sample = false
    var visitOrder: Binding<Bool>? = nil
    var changed: (PlayGoals) -> Void = { _ in }
    @State private var plan: PlayGoals?
    @State private var saving = false
    @State private var failure: String?

    var body: some View {
        TimelineView(.everyMinute) { clock in
            GuideRoom {
                if let failure {
                    Text(failure)
                    Button("Reload visit journal") { Task { await load() } }
                }
                if let plan, let round = NeighborRound(card: card, reports: plan.visits, goals: plan.goals,
                                                       now: clock.date, lowestFavorFirst: visitOrder?.wrappedValue ?? localOrder) {
                    let gifts = round.remainingGiftIDs
                    Section {
                        NavigationLink("Check daily chats") {
                            NeighborChatsView(journal: journal, scope: scope, card: card)
                        }
                        NavigationLink("Neighbor requests") {
                            NeighborRequestsView(journal: journal, scope: scope, sample: sample)
                        }
                        if let roster = card.roster, roster.names.contains(where: { roster.favorLevel(for: $0) != nil }) {
                            Toggle("Lowest favor first", isOn: visitOrder ?? $localOrder)
                            if visitOrder?.wrappedValue ?? localOrder {
                                Text("Unknown levels come last. Ties follow visit history. Gift packing follows this order.")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        if let next = round.next {
                            Text("Next visit: \(gameNames.neighbor(named: next.name))").font(.headline)
                            if !sample, let hints = next.giftClues {
                                ForEach(hints.lines, id: \.self) { line in
                                    Text(line).font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                            NavigationLink("Gift guide for \(gameNames.neighbor(named: next.name))") {
                                NeighborGuideView(journal: journal, scope: scope, sample: sample, initialName: next.name, rosterCard: card)
                            }
                        } else { Text(round.advice(names: gameNames, copy: .player)) }
                        if !sample {
                            NavigationLink("Plan gifts for the whole round") {
                                NeighborGiftRoundView(journal: journal, scope: scope, rosterCard: card)
                            }
                        }
                    } footer: { Text("\(card.source) · \(card.observedAt.formatted()). Today follows your device calendar.") }
                    if let first = gifts.first {
                        Section {
                            let packing = plan.packRecipes([], giftGoals: gifts)
                            Text(packing.playerNextAction)
                            NavigationLink("Check gifts for this round") {
                                RecipeBagView(goalID: first, journal: journal, scope: scope, sample: sample,
                                              countsChanged: update, include: Array(gifts.dropFirst()))
                            }
                            .disabled(saving)
                        } footer: {
                            Text("One planned gift per remaining stop, matched by name. Check availability in game. Marking a visit leaves the gift goal open.")
                        }
                    }
                    GuideSection("Visit journal") {
                        ForEach(round.stops) { stop in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(card.roster?.label(for: stop.name, names: gameNames, copy: .player) ?? gameNames.neighbor(named: stop.name)).font(.headline)
                                Text(stop.lastVisit.map { String(localized: "Last reported visit: \($0.displayDate)", locale: PlayerLanguage.locale) } ?? String(localized: "No visit recorded"))
                                    .font(.footnote).foregroundStyle(.secondary)
                                if let visit = stop.lastNote, let words = visit.note {
                                    let date = visit.reportedAt.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(PlayerLanguage.locale))
                                    Text("Your note · \(date)\n\(words)")
                                        .font(.footnote)
                                }
                                if let note = stop.giftNote(names: gameNames, copy: .player) { Text(note) }
                                ForEach(stop.requestGoals) { goal in
                                    NavigationLink {
                                        PlayPlanView(journal: journal, scope: scope, sample: sample, requestedGoalID: goal.id)
                                    } label: {
                                        if let report = goal.neighborRequest {
                                            VStack(alignment: .leading) {
                                                Text(report.displayTitle)
                                                Text(report.objective).font(.footnote).foregroundStyle(.secondary)
                                            }
                                        }
                                    }
                                    .buttonStyle(.borderless)
                                }
                                if stop.id != round.next?.id {
                                    NavigationLink("Gift guide for \(gameNames.neighbor(named: stop.name))") {
                                        NeighborGuideView(journal: journal, scope: scope, sample: sample, initialName: stop.name, rosterCard: card)
                                    }
                                    .buttonStyle(.borderless)
                                }
                                NeighborVisitButton(stop: stop, journal: journal, scope: scope, saving: $saving, changed: update)
                                if stop.visitedToday && !sample {
                                    NeighborVisitNoteButton(stop: stop, journal: journal, scope: scope, saving: $saving, changed: update)
                                }
                            }
                        }
                        if let coverage = card.roster?.coverage(copy: .player), !coverage.isEmpty { Text(coverage).foregroundStyle(.secondary) }
                    }
                } else if failure == nil { ProgressView("Opening visit journal…") }
            }
        }
        .navigationTitle("Neighbor visits")
        .task { await load() }
    }

    private func update(_ plan: PlayGoals) {
        self.plan = plan
        changed(plan)
    }

    @MainActor private func load() async {
        do {
            let latest = try await journal.read(scope)
            if let plan, plan != latest { changed(latest) }
            plan = latest
            failure = nil
        } catch { failure = String(localized: "Couldn’t read this planet’s visits.") }
    }
}

struct PlanetQuestions: View {
    @Environment(\.gameNames) private var gameNames
    let scope: PlayGoalScope
    let cards: [PlanetReading]
    let goals: PlayGoalJournal
    let sample: Bool
    var savedGoal: PlayGoal?
    var clue: CollectionSearch?
    var visit: VisitQuestion?
    var harvest: [HarvestStack]?
    var targetDough: Int?
    var travel = SaleTravel()
    var directAnswer = false
    var directQuestion: String?
    @Environment(\.dismiss) private var dismiss
    private struct Selection: Identifiable {
        let question: LocalPlanetSession.Question
        let harvest: [HarvestStack]?
        var goalID: UUID?
        var visit: VisitQuestion?
        var id: String { question.id }
    }

    @State private var session: LocalPlanetSession?
    @State private var choices: [LocalPlanetSession.Question] = []
    @State private var selected: Selection?
    @State private var questionSearch = ""
    @State private var failure: String?
    @State private var attempt = 0

    private var directOperation: String {
        if let directQuestion { return directQuestion }
        if savedGoal != nil { return "list_play_goals" }
        if clue != nil { return "list_collection_entries" }
        return harvest == nil ? "plan_play_session" : "get_home_crop_bids"
    }

    private var questions: some View {
        let terms = questionSearch.split(whereSeparator: \.isWhitespace)
        let matches = choices.filter { question in
            terms.allSatisfy { term in
                question.title.localizedStandardContains(term) || question.detail.localizedStandardContains(term)
            }
        }
        return List {
            if session == nil && failure == nil { ProgressView("Opening planet questions…") }
            if terms.isEmpty, let savedGoal, let list = choices.first(where: { $0.id == "list_play_goals" }) {
                Section("From your play plan") {
                    Button("Check “\(gameNames.playerGoal(savedGoal))”") {
                        selected = Selection(question: list, harvest: nil, goalID: savedGoal.id)
                    }
                }
            }
            if terms.isEmpty, let visit, let plan = choices.first(where: { $0.id == "plan_play_session" }) {
                Section("From First move") {
                    Button("Check original visit") { selected = Selection(question: plan, harvest: nil, visit: visit) }
                    if let sale = choices.first(where: { $0.id == "plan_bag_sale" }) {
                        Button("Check surplus for this visit") { selected = Selection(question: sale, harvest: nil, visit: visit) }
                    }
                    Text(visit.draft).font(.footnote)
                    Text("Uses your original visit choices. Edits to the chat draft stay in chat.").font(.footnote)
                }
            }
            if terms.isEmpty, let harvest, let bids = choices.first(where: { $0.id == "get_home_crop_bids" }) {
                Section {
                    Button("Compare original harvest") { selected = Selection(question: bids, harvest: harvest) }
                } footer: {
                    Text("Uses the quantities from the comparison, including the original grades. Edits to the chat draft stay in chat.")
                }
            }
            Section {
                ForEach(matches) { question in
                    Button(question.title) { selected = Selection(question: question, harvest: nil) }
                }
                if session != nil && !terms.isEmpty && matches.isEmpty {
                    Text("No journal questions match. Try a topic like crops, Neighbors or readings.")
                        .foregroundStyle(.secondary)
                }
            } footer: {
                Text("These questions work without Apple Intelligence. Catch windows, gift preferences and house prices use public tables when available.")
            }
            if let failure {
                Text(failure).foregroundStyle(.secondary)
                if session == nil { Button("Try again") { attempt += 1 } }
            }
        }
        .navigationTitle("Planet questions")
        .barStays()
        .searchable(text: $questionSearch, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: Text("Find a journal question"))
        .sheet(item: $selected) { choice in
            if let session {
                JournalAnswer(question: choice.question, session: session, scope: scope, cards: cards,
                              goals: goals, sample: sample, goalID: choice.goalID, visit: choice.visit, harvest: choice.harvest,
                              targetDough: choice.harvest == nil ? nil : targetDough,
                              travel: choice.harvest == nil ? .init() : travel)
            }
        }
    }

    var body: some View {
        let showsDirectly = directAnswer || directQuestion != nil
        ZStack {
            if showsDirectly, let session,
               let question = choices.first(where: { $0.id == directOperation }) {
                JournalAnswer(question: question, session: session, scope: scope, cards: cards,
                              goals: goals, sample: sample, goalID: savedGoal?.id, visit: visit, harvest: harvest,
                              targetDough: targetDough, travel: travel, options: .init(search: clue ?? CollectionSearch()))
            } else if showsDirectly {
                NavigationStack {
                    questions.toolbar { Button("Done") { dismiss() } }
                }
            } else {
                questions
            }
        }
        .task(id: attempt) {
            failure = nil
            do {
                var shop: HomeShopReading?
                do { shop = try await HomeShopReading.forJournal(sample: sample) }
                catch { failure = String(localized: "Couldn’t read the home shop. Other planet questions are available.") }
                let opened = try await LocalPlanetSession.open(in: scope, readings: cards, goals: goals, homeShop: shop,
                                                               samplePrices: sample, checkIn: .device,
                                                               historyMemories: .device,
                                                               shopJournal: sample ? nil : .appDisplay,
                                                               priceNoticeSettings: { await PriceWatchAlerts.settings() },
                                                               displayAdviceCards: true)
                do {
                    let available = try await opened.questions()
                    try Task.checkCancellation()
                    choices = available
                    session = opened
                } catch { await opened.close(); throw error }
            } catch {
                if !Task.isCancelled { failure = String(localized: "Couldn’t open this planet’s local tools.") }
            }
        }
        .onDisappear {
            if let opened = session { Task { await opened.close() } }
            session = nil
            choices = []
        }
    }
}

private struct JournalAnswer: View {
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.gameNames) private var gameNames
    let question: LocalPlanetSession.Question
    let session: LocalPlanetSession
    let scope: PlayGoalScope
    let cards: [PlanetReading]
    let goals: PlayGoalJournal
    let sample: Bool
    let goalID: UUID?
    let visit: VisitQuestion?
    let harvest: [HarvestStack]?
    let targetDough: Int?
    let travel: SaleTravel
    @Environment(\.dismiss) private var dismiss
    private struct AnswerRequest: Equatable {
        let options: Options
        let language: GameLanguage
        let hasNames: Bool
    }

    @State var options = Options()
    @State private var countedGrades: [BagCrop] = []
    @State private var gradeReadFailed = false
    @FocusState private var editingAnswer: Bool
    @State private var readingMarket = false
    @State private var answer: String?
    @State private var collections: Set<CollectionNote.Category> = []
    @State private var nextOffset: Int?
    @State private var outing: CreatureOutingSelection?
    @State private var observations: [LocalPlanetSession.ReadingEvidence] = []
    @State private var goalLink: LocalPlanetSession.GoalLink?
    @State private var matchingBag: LocalPlanetSession.BagLink?
    @State private var journalPageLinks: [LocalPlanetSession.JournalPageLink] = []
    @State private var answerCards: [AnswerCard] = []
    private var isTimeline: Bool { question.id == "get_progress_timeline" }
    private var isCatchAndGive: Bool { question.id == "plan_catch_and_give" }

    private var usesMarket: Bool {
        guard !sample, goalID == nil else { return false }
        switch question.id {
        case "get_home_crop_bids", "find_seed_listings", "find_shop_stock", "get_shop_stock_changes", "get_returning_player_brief", "plan_bag_sale", "check_price_watches":
            return true
        case "plan_play_session", "get_reading_coverage":
            return scope == .personal
        default:
            return false
        }
    }

    struct Options: Equatable {
        var minutes = ""
        var focus: CollectionFocus?
        var units = ""
        var useDate = false { didSet { reportOffset = 0 } }
        var reportOffset = 0
        var goalQuery = ""
        var stockQuery = ""
        var marketID: String?
        var search = CollectionSearch() { didSet { reportOffset = 0 } }
        var source: String? { didSet { reportOffset = 0 } }
        var date = Date() { didSet { reportOffset = 0 } }
        var savedMarketUpdates = 0
    }

    @ViewBuilder private var reportFilters: some View {
        TextField("Name or clue", text: $options.search.query)
            .focused($editingAnswer)
            .submitLabel(.done)
            .onSubmit { editingAnswer = false }
        if textSize.isAccessibilitySize {
            reportStatusPicker.pickerStyle(.navigationLink)
        } else {
            reportStatusPicker.pickerStyle(.segmented)
        }
        Picker("Category", selection: $options.search.category) {
            Text("All categories").tag(nil as CollectionNote.Category?)
            ForEach(CollectionNote.Category.allCases, id: \.self) { category in
                Text(category.displayTitle).tag(Optional(category))
            }
        }
        CollectionReportFilter(after: $options.search.after)
    }

    private var reportStatusPicker: some View {
        Picker("Status", selection: $options.search.state) {
            Text("All").tag(nil as CollectionNote.State?)
            ForEach(CollectionNote.State.allCases, id: \.self) { state in
                Text(state.displayTitle).tag(Optional(state))
            }
        }
    }

    @ViewBuilder private var goalFilters: some View {
        if gradeReadFailed {
            Text("Couldn’t load the counted grades. Reopen this answer to try again.").font(.footnote)
        }
        if options.marketID == nil {
            TextField("Goal, ingredient, note or bookmark", text: $options.goalQuery)
                .focused($editingAnswer)
                .submitLabel(.done)
                .onSubmit { editingAnswer = false }
        }
        if !countedGrades.isEmpty || options.marketID != nil {
            Picker("Search by", selection: $options.marketID) {
                Text("Words").tag(nil as String?)
                Section("Counted grades") {
                    ForEach(countedGrades) { crop in
                        Text(gameNames.playerStack(crop)).tag(Optional(crop.itemID))
                    }
                }
                if let id = options.marketID, !countedGrades.contains(where: { $0.itemID == id }) {
                    Text(id).tag(Optional(id))
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("goal-grade-picker")
        }
    }

    private func readAnswer() async throws -> LocalPlanetSession.Reply {
        if question.id == "plan_goal_shopping" { return try await session.reply(question.id) }
        if let goalID { return try await session.reply("list_play_goals", goalID: goalID.uuidString) }
        if let marketID = options.marketID { return try await session.reply("list_play_goals", marketID: marketID) }
        if question.id == "find_shop_stock" { return try await session.findShopStock(query: options.stockQuery) }
        if isTimeline {
            return try await session.progressTimeline(source: options.source, since: options.useDate ? options.date : nil,
                                                      offset: options.reportOffset)
        }
        if question.id == "list_collection_entries" {
            return try await session.collectionReports(matching: options.search, offset: options.reportOffset)
        }
        let focus = question.id == "plan_play_session" ? visit?.collectionFocus ?? options.focus : nil
        return try await session.reply(
            question.id, availableMinutes: visit?.minutes ?? Int(options.minutes),
            collectionFocus: focus?.rawValue,
            cropUnits: Int(options.units), harvest: harvest, targetDough: targetDough,
            since: options.useDate ? options.date.ISO8601Format() : nil,
            source: options.source, skipGoalIDs: visit?.skipped,
            visitEstimates: visit?.estimates, firstGoalID: visit?.firstGoalID,
            reserveGoalIDs: visit?.reserveGoalIDs,
            goalQuery: question.id == "list_play_goals" ? options.goalQuery : nil, travel: travel,
            lowestFavorFirst: question.id == "plan_play_session" && visit?.lowestFavorFirst == true ? true : nil,
            reportOffset: (question.id == "get_returning_player_brief" || isCatchAndGive) && options.reportOffset > 0 ? options.reportOffset : nil,
            prioritizeReward: question.id == "plan_play_session" ? visit?.prioritizeReward : nil)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if goalID != nil {
                        Text("Where did I leave this goal?").font(.headline)
                    } else {
                        Text(harvest == nil ? question.title : String(localized: "Where should I sell this harvest?")).font(.headline)
                    }
                    switch question.id {
                    case _ where visit != nil:
                        if let visit { Text(visit.draft) }
                    case "plan_play_session", "plan_bag_sale":
                        TextField("Minutes for this visit", text: $options.minutes).keyboardType(.numberPad)
                            .focused($editingAnswer)
                        if question.id == "plan_play_session", scope.role != nil {
                            Picker("Collection focus", selection: $options.focus) {
                                Text("Usual focus").tag(nil as CollectionFocus?)
                                ForEach(CollectionFocus.allCases, id: \.self) { focus in
                                    Text(focus.playerTitle).tag(Optional(focus))
                                }
                            }
                        }
                        Text("Leave minutes blank for your usual budget. Changes apply only to this answer.")
                            .font(.footnote).foregroundStyle(.secondary)
                    case "list_play_goals" where goalID == nil:
                        goalFilters
                    case "find_shop_stock":
                        TextField("Item name", text: $options.stockQuery)
                            .focused($editingAnswer)
                            .submitLabel(.done)
                            .onSubmit { editingAnswer = false }
                    case "list_collection_entries":
                        reportFilters
                    case "compare_planet_readings", "compare_neighbor_rosters", "get_progress_timeline", "get_shop_stock_changes", "get_returning_player_brief":
                        if ["compare_planet_readings", "get_returning_player_brief"].contains(question.id) || isTimeline {
                            let sources = Set(cards.filter { $0.role == scope.role }.map(\.source)).sorted()
                            if sources.count > 1 {
                                Picker("Reading source", selection: $options.source) {
                                    Text("All sources").tag(nil as String?)
                                    ForEach(sources, id: \.self) { source in
                                        Text(source).tag(Optional(source))
                                    }
                                }
                            }
                        }
                        Toggle("Compare from a date", isOn: $options.useDate)
                        if options.useDate {
                            DatePicker("Since", selection: $options.date)
                            Text(["get_shop_stock_changes", "get_returning_player_brief"].contains(question.id) ? String(localized: "Uses each section’s last reading at or before this time.")
                                 : String(localized: "Uses the last reading at or before this time.")).font(.footnote).foregroundStyle(.secondary)
                        }
                    case "get_home_crop_bids":
                        if let harvest {
                            Text(harvest.harvestSummary)
                            if let targetDough { Text("Raise at least \(targetDough) Dough") }
                        } else {
                            TextField("Units to price per crop", text: $options.units).keyboardType(.numberPad)
                                .focused($editingAnswer)
                        }
                    default: EmptyView()
                    }
                }
                if answer != nil, !answerCards.isEmpty {
                    Section("Answer") {
                        AnswerCards(cards: answerCards, scope: scope, readings: cards, goals: goals, sample: sample)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }
                }
                // The dated words stay in full under a card, for reading closely, copying and VoiceOver.
                Section(answerCards.isEmpty ? String(localized: "Answer") : String(localized: "In full")) {
                    if let answer {
                        Text(answer).textSelection(.enabled).accessibilityIdentifier("journal-answer-text")
                    }
                    else { ProgressView("Reading…") }
                    if let nextOffset {
                        Button(isCatchAndGive ? String(localized: "More catches") : isTimeline ? String(localized: "Older comparisons") : String(localized: "Next reports")) {
                            options.reportOffset = nextOffset
                        }
                    }
                    if options.reportOffset > 0 {
                        Button(isCatchAndGive ? String(localized: "Previous catches") : isTimeline ? String(localized: "Newer comparisons") : String(localized: "Previous reports")) {
                            let step = isCatchAndGive ? CatchGuide.pageSize : isTimeline ? LocalPlanetSession.timelinePageSize : LocalPlanetSession.collectionPageSize
                            options.reportOffset = max(0, options.reportOffset - step)
                        }
                    }
                }
                JournalAnswerLinks(operations: [question.id], scope: scope, cards: cards, goals: goals,
                                   sample: sample, collections: collections, outings: outing.map { [$0] } ?? [],
                                   searches: question.id == "list_collection_entries" ? [options.search] : [],
                                   observations: observations, goalLinks: goalLink.map { [$0] } ?? [],
                                   matchingBags: matchingBag.map { [$0] } ?? [],
                                   journalPageLinks: journalPageLinks,
                                   onCard: AnswerCards.offered(answerCards, scope: scope, sample: sample))
            }
            // Refresh on return from an edit while preserving this answer’s visit settings.
            .task {
                guard question.id == "list_play_goals", goalID == nil, scope.role != nil else { return }
                do {
                    let plan = try await goals.read(scope)
                    guard !Task.isCancelled else { return }
                    gradeReadFailed = false
                    countedGrades = plan.cropBag
                } catch {
                    guard !Task.isCancelled else { return }
                    gradeReadFailed = true
                    countedGrades = []
                }
            }
            .task(id: AnswerRequest(options: options, language: gameNames.language, hasNames: !gameNames.isEmpty)) {
                collections = []
                nextOffset = nil
                outing = nil
                observations = []
                goalLink = nil
                matchingBag = nil
                journalPageLinks = []
                answerCards = []
                guard validMinutes(options.minutes) else {
                    answer = String(localized: "Enter a whole number from 1 to 1440 minutes.")
                    return
                }
                guard options.units.isEmpty || (Int(options.units) ?? 0) > 0 else {
                    answer = String(localized: "Enter a positive whole number of units.")
                    return
                }
                answer = nil
                do {
                    while !Task.isCancelled {
                        let result = try await readAnswer()
                        try Task.checkCancellation()
                        answer = result.displayText
                        collections = result.collections
                        nextOffset = result.nextOffset
                        outing = result.outing
                        observations = result.observations
                        goalLink = result.goal
                        matchingBag = result.matchingBag
                        journalPageLinks = result.journalPageLinks
                        answerCards = result.displayCards
                        guard let change = result.nextPriceChange else { break }
                        try await Task.sleep(for: .seconds(max(0, change.timeIntervalSinceNow)))
                    }
                } catch {
                    if !Task.isCancelled {
                        answer = visit == nil
                            ? PlayerError.message(error, fallback: "Couldn’t read this answer. Close it and try again.")
                            : PlayerError.message(error, fallback: "Couldn’t check the original visit. Return to First move and reopen it with your current goals.")
                    }
                }
            }
            .accessibilityIdentifier("journal-answer")
            .scrollDismissesKeyboard(.immediately)
            .onDisappear { editingAnswer = false }
            .navigationTitle("Journal answer")
            .barStays()
            // The page presents this. On an iPhone Duo a sheet that belongs to a button in the bar does not open.
            .readsStarmigo(when: $readingMarket) { options.savedMarketUpdates += 1 }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    if usesMarket {
                        Button("Market") {
                            editingAnswer = false
                            readingMarket = true
                        }
                            .disabled(readingMarket)
                            .accessibilityLabel("Read current Starmigo prices")
                            .accessibilityIdentifier("journal-answer-market")
                    }
                    Button { dismiss() } label: {
                        if textSize.isAccessibilitySize { Text("Close") } else { Text("Close answer") }
                    }
                    .accessibilityLabel("Close answer")
                }
                ToolbarItemGroup(placement: .keyboard) {
                    if question.id != "list_collection_entries" {
                        Spacer()
                        Button("Done") { editingAnswer = false }
                    }
                }
            }
        }
    }
}

/// Only real journal operations can suggest destinations. The model never supplies navigation targets.
struct JournalAnswerLinks: View {
    let operations: [String]
    let scope: PlayGoalScope
    let cards: [PlanetReading]
    let goals: PlayGoalJournal
    let sample: Bool
    var collections: Set<CollectionNote.Category> = []
    var outings: [CreatureOutingSelection] = []
    var searches: [CollectionSearch] = []
    var observations: [LocalPlanetSession.ReadingEvidence] = []
    var goalLinks: [LocalPlanetSession.GoalLink] = []
    var matchingBags: [LocalPlanetSession.BagLink] = []
    var journalPageLinks: [LocalPlanetSession.JournalPageLink] = []
    /// Destinations an answer card above already offers. They are not repeated as plain links.
    var onCard: [AnswerCard.Action] = []

    private func outingTitle(_ selection: CreatureOutingSelection) -> String {
        let conditions = selection.conditions
        var parts = [String(localized: "Plan a creature outing")]
        if !selection.query.isEmpty { parts.append("“\(selection.query)”") }
        return (parts + conditions.labels(copy: .player)).joined(separator: " · ")
    }

    var body: some View {
        let used = Set(operations)
        if !sample {
            ForEach(journalPageLinks, id: \.self) { link in
                RecalledPages(scope: link.scope, ids: [link.pageID], previewFirstPicture: link.previewFirstPicture)
            }
        }
        if let role = scope.role {
            ForEach(observations, id: \.self) { evidence in
                if evidence.latest.role == role {
                    if let earlier = evidence.earlier {
                        if let progress = try? PlanetProgress(earlier: earlier, latest: evidence.latest) {
                            NavigationLink {
                                ReadingComparisonView(progress: progress)
                            } label: {
                                VStack(alignment: .leading) {
                                    Text("Open this comparison")
                                    Text("\(earlier.source) · \(earlier.observedAt.formatted()) → \(evidence.latest.source) · \(evidence.latest.observedAt.formatted())")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    } else {
                        NavigationLink {
                            SavedReadingView(card: evidence.latest)
                        } label: {
                            VStack(alignment: .leading) {
                                Text("Open this reading")
                                if observations.count > 1 {
                                    Text("\(evidence.latest.source) · \(evidence.latest.observedAt.formatted())")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            let categories = outings.isEmpty ? collections : collections.subtracting([.creatures])
            ForEach(CollectionNote.Category.allCases.filter { categories.contains($0) }, id: \.self) { category in
                CollectionVisitLink(categoryName: category.rawValue, journal: goals, scope: scope, sample: sample)
            }
            ForEach(outings, id: \.self) { selection in
                NavigationLink(outingTitle(selection)) {
                    CreatureOutingView(journal: goals, scope: scope, sample: sample,
                                       clue: selection.query, conditions: selection.conditions,
                                       includeVignettes: selection.includeVignettes)
                }
            }
        }
        if !sample, scope == .personal, !onCard.contains(.openMarket),
           !used.isDisjoint(with: ["get_home_crop_bids", "get_crop_price_history", "get_shop_stock_changes", "find_seed_listings", "find_shop_stock", "check_price_watches", "change_price_watch",
                                   "compare_crop_bids", "assess_home_crop_bids", "refresh_market"]) {
            NavigationLink("Open home crop bids") { HomeShopView() }
        }
        if used.contains("find_what_to_catch") {
            NavigationLink("What can I catch?") {
                CatchGuideView(journal: goals, scope: scope, sample: sample)
            }
        }
        if used.contains("compare_crops_to_plant") {
            NavigationLink("What should I plant?") {
                PlantingView(journal: goals, scope: scope, sample: sample)
            }
        }
        if used.contains("find_who_likes_item") {
            NavigationLink("Who would like this?") {
                GiftFinderView(journal: goals, scope: scope, sample: sample, readings: cards)
            }
        }
        if !sample {
            if used.contains("browse_shops") {
                NavigationLink("Where do I buy it?") { ShopGuideView(journal: goals, scope: scope) }
            }
            if used.contains("plan_decorating") {
                NavigationLink("Decorate a room or garden") { DecorateView(journal: goals, scope: scope) }
            }
            if used.contains("plan_furniture") {
                NavigationLink("How do I get this piece?") { FurnitureFinderView(journal: goals, scope: scope) }
            }
            if used.contains("plan_outfit") {
                NavigationLink("Plan an outfit") { OutfitPlanView(journal: goals, scope: scope) }
            }
            if used.contains("find_crafts_from_my_bag") {
                NavigationLink("What can my bag craft?") { BagCraftsView(journal: goals, scope: scope) }
            }
        }
        if used.contains("lookup_cooking_recipe"), !onCard.contains(.openRecipes) {
            NavigationLink("Open recipe guide") {
                RecipeGuideView(journal: goals, scope: scope, sample: sample)
            }
        }
        if !sample {
            if !used.isDisjoint(with: ["plan_cooking_progress", "get_chef_level_requirements", "record_cooking_report", "list_cooking_reports",
                                       "record_recipe_book", "list_recipe_book", "compare_recipe_book"]) {
                NavigationLink("Plan Chef progress") { CookingPlanView(journal: goals, scope: scope, mode: .progress) }
            }
            if used.contains("resolve_quest_dish") {
                NavigationLink("Identify a quest dish") { CookingPlanView(journal: goals, scope: scope, mode: .quest) }
            }
        }
        if !used.isDisjoint(with: ["plan_crop_care", "plan_seed_shopping", "plan_crop_breeding", "plan_seed_planting",
                                   "record_crop_field_report", "list_crop_field_reports"]) {
            NavigationLink("Open crop care") {
                CropCareView(journal: goals, scope: scope, sample: sample)
            }
        }
        if !used.isDisjoint(with: ["plan_neighbor_gift", "lookup_neighbor_gifts", "plan_neighbor_gift_from_journal",
                                   "record_neighbor_gift_count", "plan_neighbor_gift_round", "record_neighbor_gift",
                                   "find_who_likes_item", "plan_neighbor_invitation", "record_move_in_progress", "save_move_in_goal",
                                   "list_neighbor_gifts", "get_neighbor_wardrobe_guide"]), !onCard.contains(.openGifts) {
            NavigationLink("Open Neighbor gift guide") {
                NeighborGuideView(journal: goals, scope: scope, sample: sample, rosterCard: cards.first { $0.roster != nil }, readings: cards)
            }
        }
        if used.contains("plan_luca_arbor") {
            NavigationLink("Luca Arbor rewards and costs") { ArborView(readings: cards, role: scope.role) }
        }
        if used.contains("plan_memo") {
            NavigationLink("Memos and unlocks") {
                MemoGuideView(journal: goals, scope: scope, sample: sample)
            }
        }
        if used.contains("plan_goal_shopping") {
            NavigationLink("Shopping list") {
                GoalShoppingView(journal: goals, scope: scope, sample: sample) { _ in }
            }
        }
        if used.contains("search_game_guides") {
            NavigationLink("Explore game guides") { GameGuidesView(journal: goals, scope: scope, sample: sample) }
        }
        if used.contains("get_game_calendar") {
            NavigationLink("Open game calendar") { GameCalendarView() }
        }
        if used.contains("get_event_calendar") {
            NavigationLink("Open event deadlines") { GameEventCalendarView() }
        }
        if used.contains("get_game_news") {
            NavigationLink("Open game news") { GameNewsView() }
        }
        if used.contains("list_redeem_codes") {
            NavigationLink("Open redeem codes") { RedeemCodesView() }
        }
        if used.contains("plan_starsea_voyage") {
            NavigationLink("Open the Starsea planner") {
                VoyagePlanView(context: TonightContext(journal: goals, scope: scope, sample: sample, readings: cards))
            }
        }
        if !used.isDisjoint(with: ["lookup_game_reference", "plan_vignette", "save_vignette_goal"]) {
            NavigationLink("Browse reference tables") { ReferenceTablesView(journal: goals, scope: scope, sample: sample) }
        }
        if !used.isDisjoint(with: ["plan_snowfall_invitation", "plan_snowfall_keepsake", "list_snowfall_reports", "record_snowfall_report"]) {
            NavigationLink("Season of Snowfall") {
                SnowfallView(journal: goals, scope: scope, sample: sample)
            }
        }
        if scope.role != nil, !used.isDisjoint(with: ["plan_neighbor_chats", "list_neighbor_chats", "record_neighbor_chat", "forget_neighbor_chat"]) {
            NavigationLink("Open Neighbor chats") {
                NeighborChatsView(journal: goals, scope: scope, card: cards.first { $0.roster != nil })
            }
        }
        if scope.role != nil, !used.isDisjoint(with: ["list_neighbor_requests", "record_neighbor_request"]) {
            NavigationLink("Open Neighbor requests") {
                NeighborRequestsView(journal: goals, scope: scope, sample: sample)
            }
        }
        if !used.isDisjoint(with: ["get_web_check_in_calendar", "get_saved_web_check_in", "check_web_check_in_now"]) {
            NavigationLink("Open web check-in rewards") { WebCheckInView() }
        }
        if !used.isDisjoint(with: ["get_recorded_wallet", "plan_play_session", "list_play_goals", "list_saved_tasks",
                                   "add_saved_task", "save_daily_tasks", "set_saved_task_done", "change_play_goal", "plan_neighbor_gift", "save_vignette_goal",
                                   "delete_play_goal", "undo_goal_deletion"]) {
            ForEach(matchingBags.filter { $0.scope == scope }, id: \.self) { bag in
                if let first = bag.goals.first {
                    NavigationLink {
                        RecipeBagView(goalID: first.id, journal: goals, scope: scope, sample: sample,
                                      include: bag.goals.dropFirst().map(\.id), expectedTargets: bag.targets)
                    } label: {
                        SharedBagLabel(titles: bag.goals.map(\.title))
                    }
                    .accessibilityIdentifier("answer-matching-bag")
                }
            }
            ForEach(goalLinks.filter { $0.scope == scope }) { link in
                if let target = link.packingTarget {
                    NavigationLink(target.bagLabel(for: link.title)) {
                        RecipeBagView(goalID: link.id, journal: goals, scope: scope, sample: sample,
                                      expectedTargets: [link.id: target])
                    }
                }
                NavigationLink("Open “\(link.title)”") {
                    PlayPlanView(journal: goals, scope: scope, sample: sample, readings: cards,
                                 openedFromAnswer: true, requestedGoalID: link.id)
                }
                if link.isOpen {
                    NavigationLink("Try “\(link.title)” first in a new visit") {
                        FirstMoveView(goals: goals, scope: scope, cards: cards, sample: sample, firstGoalID: link.id)
                    }
                }
            }
            if !onCard.contains(.openPlan) {
                NavigationLink("Open this play plan") {
                    PlayPlanView(journal: goals, scope: scope, sample: sample, readings: cards, openedFromAnswer: true)
                }
            }
        }
        if used.contains("get_launch_reward_rules") {
            NavigationLink("Open in-game launch rewards") { LaunchRewardsView() }
        }
        if !sample, !used.isDisjoint(with: ["search_daily_tasks", "plan_daily_tasks", "save_daily_tasks", "plan_play_session", "plan_before_reset"]) {
            NavigationLink("Open Daily tasks") {
                DailyGuideView(journal: goals, scope: scope, sample: sample)
            }
        }
        if let role = scope.role {
            if !used.isDisjoint(with: ["list_collection_entries", "record_collection_entry", "add_collection_names", "record_collection_page", "record_catch", "take_back_catch",
                                       "next_collection_visit", "plan_play_session"]) {
                ForEach(searches.isEmpty ? [CollectionSearch()] : searches, id: \.self) { search in
                    let label = searches.count > 1 && !search.summary.isEmpty
                        ? String(localized: "My collection notes · \(search.summary)", locale: PlayerLanguage.locale) : String(localized: "My collection notes")
                    NavigationLink(label) {
                        CollectionNotesView(journal: goals, scope: scope, sample: sample, search: search)
                    }
                }
            }
            if !used.isDisjoint(with: ["plan_museum_donations", "plan_saved_museum_donations", "list_museum_donations", "record_museum_donations"]) {
                NavigationLink("Omni-Gallery donations") {
                    MuseumGuideView(journal: goals, scope: scope, sample: sample)
                }
            }
            if !used.isDisjoint(with: ["get_crop_bag", "change_crop_bag", "plan_bag_sale", "record_named_bag_counts", "change_bag_by_name",
                                       "undo_bag_change", "review_bag_space", "find_item_uses"]), !onCard.contains(.countBag) {
                NavigationLink("Check this bag") {
                    CropBagView(journal: goals, scope: scope, sample: sample)
                }
            }
            if used.contains("plan_dish_discoveries") && !collections.contains(.dishes) {
                NavigationLink("Discover a dish") {
                    DishDiscoveryView(journal: goals, scope: scope, sample: sample)
                }
            }
            if used.contains("find_dishes_from_my_bag") {
                NavigationLink("What can I make?") {
                    PantryView(journal: goals, scope: scope, sample: sample)
                }
            }
            if !used.isDisjoint(with: ["get_collection_progress", "next_collection_visit", "plan_omnidex_rewards", "record_omnidex_count", "list_omnidex_counts"]) {
                NavigationLink("Find my next reward") {
                    RewardVisit(readings: cards, journal: goals, scope: scope, sample: sample)
                }
            }
            if let card = cards.first(where: { $0.role == role && $0.roster != nil }) {
                if used.contains("plan_resident_birthdays") {
                    NavigationLink("Resident birthdays") {
                        ResidentBirthdayView(card: card, journal: goals, scope: scope, sample: sample)
                    }
                }
                if !used.isDisjoint(with: ["plan_neighbor_round", "set_neighbor_visited", "get_resident_roster", "compare_neighbor_rosters",
                                               "list_neighbor_visits"]) {
                    NavigationLink("Open today’s visits") {
                        NeighborRoundView(card: card, journal: goals, scope: scope, sample: sample)
                    }
                }
            }
        }
    }
}

extension PlanetReading.Section {
    var displayTitle: String {
        switch self {
        case .profile: String(localized: "Profile")
        case .activity: String(localized: "Account activity")
        case .record: String(localized: "Record card")
        case .summary: String(localized: "Omnidex summary")
        case .categories: String(localized: "Omnidex categories")
        case .neighbors: String(localized: "Neighbor list")
        }
    }
}
