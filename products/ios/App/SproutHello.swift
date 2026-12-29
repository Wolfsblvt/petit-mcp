import PlanetCore
import PlanetTools
import SwiftUI

/// Sprout's own mark, in the appearance for the ground behind her.
struct SproutMark: View {
    @Environment(\.colorScheme) private var scheme
    var size: CGFloat = 56

    var body: some View {
        if let mark = UIImage(named: scheme == .dark ? "on-dark-2048x1581" : "on-light-2048x1581") {
            Image(uiImage: mark).renderingMode(.original).resizable().scaledToFit()
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }
}

extension View {
    /// The ground of Ask: the journal's dotted paper by day and its night sky in the dark appearance.
    @ViewBuilder func sproutAskGround() -> some View {
        if GuideLook.ask { guideRoomGround() } else { self }
    }

    /// The journal's ink for words on that ground. Only for lines that present no sheet, because a sheet takes
    /// the colours of the view that presents it.
    @ViewBuilder func sproutAskInk() -> some View {
        if GuideLook.ask {
            foregroundStyle(GuidePagePalette.ink, GuidePagePalette.quiet)
        } else {
            self
        }
    }
}

/// A button that stands as a row on a slip of paper: its own words in the ink, and the sign at the end of the line.
struct SproutRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label.multilineTextAlignment(.leading)
            Spacer(minLength: 8)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary).accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, minHeight: 44)
        .contentShape(Rectangle())
        .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// A question that stands ready the first time someone opens Ask.
struct SproutStarter: Identifiable {
    enum Tap {
        /// The app answers this one itself, at once.
        case ask(SproutSignpost)
        /// The beginning of a question. It goes into the field for the player to finish.
        case begin
    }

    let id: String
    /// In the player's language. A beginning ends with “…”.
    let words: String
    let tap: Tap

    /// What goes into the field for a beginning: its words up to the gap.
    var beginning: String {
        words.replacingOccurrences(of: "…", with: "").trimmingCharacters(in: .whitespaces) + " "
    }

    /// The everyday questions pretend visitors brought with them. Each one leads to a place the app has.
    static var everyday: [SproutStarter] {
        [
            .init(id: "catch", words: String(localized: "What can I catch right now?"), tap: .ask(.catchNow)),
            .init(id: "recipe", words: String(localized: "What do I need for …"), tap: .begin),
            .init(id: "price", words: String(localized: "How much do I get for …"), tap: .begin),
            .init(id: "gift", words: String(localized: "What should I give …"), tap: .begin),
            .init(id: "privacy", words: String(localized: "Who can read my journal?"), tap: .ask(.whoReads)),
        ]
    }
}

/// Sprout's hello on an empty conversation, with the questions that stand ready under it.
///
/// `first` is the row the chat already had before the others: the offline answer for what the player came with.
struct SproutHello<First: View>: View {
    @Environment(\.dynamicTypeSize) private var textSize
    private let starters: [SproutStarter]
    private let choose: @MainActor (SproutStarter) -> Void
    private let first: First

    init(starters: [SproutStarter], choose: @escaping @MainActor (SproutStarter) -> Void, @ViewBuilder first: () -> First) {
        self.starters = starters
        self.choose = choose
        self.first = first()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            let greeting = VStack(alignment: .leading, spacing: 4) {
                Text("Hi. I’m Sprout.").font(.guideHand)
                    .accessibilityAddTraits(.isHeader)
                Text("I’m a spirit, and I come along on your planet. Know what to ask? Lovely. If not, I’ve got a few.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            if textSize.isAccessibilitySize {
                // Her mark steps aside at the largest sizes, as the planet does on a guide page.
                greeting
            } else {
                HStack(alignment: .top, spacing: 12) {
                    SproutMark()
                    greeting
                }
            }
            GuidePaper {
                first
                ForEach(starters) { starter in
                    Divider()
                    Button { choose(starter) } label: {
                        switch starter.tap {
                        case .ask: GuidePaperRow(starter.words)
                        case .begin: GuidePaperRow(starter.words, symbol: "pencil")
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(starter.tapHint)
                    .accessibilityIdentifier("sprout-starter-\(starter.id)")
                }
            }
        }
        .sproutAskInk()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sprout-hello")
    }
}

private extension SproutStarter {
    var tapHint: Text {
        switch tap {
        case .ask: Text("Sprout answers this herself.")
        case .begin: Text("Puts the beginning in the field for you to finish.")
        }
    }
}

/// Who answers and where a question goes, in one line, with the exact list one tap away.
struct SproutWhereItGoes: View {
    let line: String
    @Binding var showingList: Bool

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 8) { parts }
            VStack(alignment: .leading, spacing: 2) { parts }
        }
        .font(.caption)
    }

    @ViewBuilder private var parts: some View {
        Text(line).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            .sproutAskInk()
        Button("What is sent") { showingList = true }
            .accessibilityIdentifier("sprout-what-is-sent")
    }
}

/// The exact list behind “What is sent”. A plain list, shown as a sheet or pushed from an answer.
struct SproutSentList: View {
    var body: some View {
        List {
            Section("Your journal") {
                Text("Your journal is kept on this device, and other players can’t see it. Sprout can read your pages to answer you, except the ones marked “Just for you”.")
            }
            Section("When Sprout answers on this device") {
                Text("Apple Intelligence runs on this device, and your messages with it stay in this chat. The answers Sprout looks up herself are worked out here too.")
                Text("Catalogue lookups send the recipe or Neighbor name or slug to Miracle Parade. Web rewards use HoYoLAB’s public calendar without sending your count to HoYoLAB.")
            }
            Section("When you choose an online model") {
                Text("Apple’s servers, OpenAI or Claude only receive a conversation you start with them. Each one lists what it receives before you start.")
            }
        }
        .navigationTitle("What is sent")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// A place the app leads to from an answer it gave without a model.
enum SproutPlace: Hashable {
    /// The guide, with the dish to look up at once. Without a name where the guide has no search, as on the sample planet.
    case recipe(String?)
    /// The price lookup, with the item already in its field.
    case price(String)
    case nextHouse
    /// The guide, with the Neighbor's name already in its field.
    case gifts(String?)
    case catching
    case market
    case sentList
}

/// The link under such an answer. The name the player typed is already filled in on the page it opens.
/// The question was read in small letters, so the name gets its capitals back for the player.
struct SproutPlaceLink: View {
    let place: SproutPlace
    let scope: PlayGoalScope
    let cards: [PlanetReading]
    let goals: PlayGoalJournal
    let sample: Bool

    var body: some View {
        switch place {
        case .recipe(let typed):
            if let dish = typed?.localizedCapitalized {
                NavigationLink {
                    RecipeGuideView(journal: goals, scope: scope, sample: sample, openingOn: dish)
                } label: {
                    Text("Look up “\(dish)” in the recipe guide")
                }
            } else {
                NavigationLink("Open recipe guide") { RecipeGuideView(journal: goals, scope: scope, sample: sample) }
            }
        case .price(let typed):
            let item = typed.localizedCapitalized
            NavigationLink { NormalSellPriceView(query: item) } label: { Text("Look up the price of “\(item)”") }
        case .nextHouse:
            NavigationLink("What does the next house cost?") {
                HouseGuideView(planets: [], initial: nil, files: DeviceJournal(.files), cards: .connectedCards)
            }
        case .gifts(let typed):
            let roster = cards.first { $0.roster != nil }
            if let neighbor = typed?.localizedCapitalized {
                NavigationLink {
                    NeighborGuideView(journal: goals, scope: scope, sample: sample, initialName: neighbor,
                                      rosterCard: roster, readings: cards)
                } label: {
                    Text("Look up “\(neighbor)” in the Neighbor gift guide")
                }
            } else {
                NavigationLink("Open Neighbor gift guide") {
                    NeighborGuideView(journal: goals, scope: scope, sample: sample, rosterCard: roster, readings: cards)
                }
            }
        case .catching:
            NavigationLink("What can I catch?") { CatchGuideView(journal: goals, scope: scope, sample: sample) }
        case .market:
            NavigationLink("Open home crop bids") { HomeShopView() }
        case .sentList:
            NavigationLink("What is sent") { SproutSentList() }
        }
    }
}

/// What Sprout does with an everyday question when no model answers it.
struct SproutOwnDesk {
    let scope: PlayGoalScope
    let cards: [PlanetReading]
    let goals: PlayGoalJournal
    let sample: Bool

    struct Outcome {
        let message: JournalMessage
        /// True when the message holds the answer. False when it only leads to the place that has it.
        let answered: Bool
    }

    /// The journal's local operations, opened as Planet questions opens them. No model is involved.
    @MainActor
    func open() async throws -> LocalPlanetSession {
        let shop = try? await HomeShopReading.forJournal(sample: sample)
        return try await LocalPlanetSession.open(in: scope, readings: cards, goals: goals, homeShop: shop,
                                                 samplePrices: sample, checkIn: .device, historyMemories: .device,
                                                 shopJournal: sample ? nil : .appDisplay,
                                                 priceNoticeSettings: { await PriceWatchAlerts.settings() },
                                                 displayAdviceCards: true)
    }

    /// Answer from the journal's own operations, or lead to the place that can.
    ///
    /// Pass no session to skip the lookup, as after a stopped response. The fixed answers need none.
    @MainActor
    func answer(_ signpost: SproutSignpost, session: LocalPlanetSession?) async -> Outcome {
        switch signpost {
        case .whoIsSprout:
            return said(String(localized: "I’m Sprout. I’m a spirit, and I come along on your planet. By myself I can look up a dish, a price, what’s out to catch and what to do first. For anything else I need a model to think with."),
                        answered: true)
        case .whoReads:
            return said(String(localized: "Your journal is kept on this device, and other players can’t see it. I can read your pages to answer you, except the ones marked “Just for you”. A question only goes to an online model if you pick Apple’s servers, OpenAI or Claude yourself."),
                        place: .sentList, answered: true)
        case .nextHouse:
            // Saving a house as a goal belongs to the player's own plan, so the sample planet only says where to look.
            return said(String(localized: "What the next house costs is in the Almanac."),
                        place: sample ? nil : .nextHouse, answered: false)
        case .gifts(let neighbor):
            return said(String(localized: "The gift guide knows what Neighbors like."),
                        place: .gifts(named(neighbor)), answered: false)
        case .market:
            // The home shop belongs to the player's own journal, as under an answer about prices.
            guard !sample, scope == .personal else {
                return said(String(localized: "Today’s prices are in the Market. I can’t open it from here."), answered: false)
            }
            return said(String(localized: "Today’s prices are in the Market."), place: .market, answered: false)
        case .recipe, .price, .catchNow, .firstMove:
            break
        }
        var replies: [LocalPlanetSession.Reply] = []
        if let session { replies = (try? await session.ownAnswer(to: signpost)) ?? [] }
        guard !replies.isEmpty, !Task.isCancelled else { return unanswered(signpost) }
        let found = replies.contains { !$0.displayCards.isEmpty }
        let canonical = replies.map(\.text).joined(separator: "\n")
        // A card is the answer and Sprout only says where it came from. Without a card the reading is the answer.
        let shown = found ? String(localized: "I looked that up myself.")
            : replies.map(\.displayText).joined(separator: "\n")
        var place: SproutPlace?
        if case .recipe(let dish) = signpost, !found { place = .recipe(named(dish)) }
        if case .price(let item) = signpost, !found { place = named(item).map { .price($0) } }
        return Outcome(message: JournalMessage(speaker: "Sprout", text: canonical, readings: replies,
                                               playerText: shown, place: place),
                       answered: true)
    }

    /// The lookup did not happen: it was stopped, or it failed. Say so and lead to the page where the player can look.
    private func unanswered(_ signpost: SproutSignpost) -> Outcome {
        switch signpost {
        case .recipe(let dish):
            return said(String(localized: "I didn’t get to look that up. Dishes are in the recipe guide."),
                        place: .recipe(named(dish)), answered: false)
        case .catchNow:
            return said(String(localized: "I can’t tell what’s out right now, and I won’t guess. The catch guide can, once it knows the hour in your game."),
                        place: .catching, answered: false)
        case .price(let item):
            return said(String(localized: "I didn’t get to look that price up."),
                        place: named(item).map { .price($0) }, answered: false)
        default:
            return said(String(localized: "I didn’t get to read your plan."), answered: false)
        }
    }

    /// The sample planet's guides hold practice pages and look nothing up, so a link there carries no name.
    private func named(_ typed: String) -> String? { sample ? nil : typed }

    private func said(_ words: String, place: SproutPlace? = nil, answered: Bool) -> Outcome {
        Outcome(message: JournalMessage(speaker: "Sprout", text: words, permitsJournalSave: false, place: place),
                answered: answered)
    }
}

/// Ask on a device without the on-device model: the same hello, the same questions and Sprout's own answers.
struct SproutOwnChat<Offline: View>: View {
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.gameNames) private var gameNames
    private let scope: PlayGoalScope
    private let cards: [PlanetReading]
    private let goals: PlayGoalJournal
    private let sample: Bool
    /// Why no model answers here, in the player's words.
    private let reason: String
    /// The question the player came with, from a goal, a note, a visit or a harvest.
    private let opening: String
    private let offline: Offline
    @State private var messages: [JournalMessage] = []
    @State private var draft = ""
    @State private var session: LocalPlanetSession?
    @State private var working: Task<Void, Never>?
    @State private var notice: String?
    @State private var showingSentList = false
    @FocusState private var draftFocused: Bool

    init(scope: PlayGoalScope, cards: [PlanetReading], goals: PlayGoalJournal, sample: Bool, reason: String,
         opening: String, @ViewBuilder offline: () -> Offline) {
        self.scope = scope
        self.cards = cards
        self.goals = goals
        self.sample = sample
        self.reason = reason
        self.opening = opening
        self.offline = offline()
    }

    private var desk: SproutOwnDesk { .init(scope: scope, cards: cards, goals: goals, sample: sample) }
    private var empty: Bool { draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        conversation
                        if textSize.isAccessibilitySize {
                            Divider()
                            composer
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding()
                }
                .onChange(of: messages.last?.id) { latest in
                    if let latest { scroll.scrollTo(latest, anchor: .bottom) }
                }
            }
            if !textSize.isAccessibilitySize {
                Divider()
                composer.padding()
            }
        }
        .sproutAskGround()
        // Attached to the page and not to a line of it, so the list keeps the system's colours.
        .sheet(isPresented: $showingSentList) {
            NavigationStack {
                SproutSentList().toolbar { Button("Done") { showingSentList = false } }
            }
        }
        .onAppear { if draft.isEmpty && messages.isEmpty { draft = opening } }
        .onDisappear {
            working?.cancel()
            if let session { Task { await session.close() } }
            session = nil
        }
    }

    @ViewBuilder private var conversation: some View {
        if messages.isEmpty {
            // A question that came with the page is already in the field. The everyday ones step aside.
            SproutHello(starters: opening.isEmpty ? SproutStarter.everyday : [], choose: choose) {
                offline.buttonStyle(SproutRowButtonStyle())
            }
            .disabled(working != nil)
        }
        ForEach(messages) { message in
            JournalMessageRow(message: message, catalogue: nil, busy: working != nil, guidesOnly: false,
                              scope: scope, cards: cards, goals: goals, sample: sample, onPaper: true)
        }
        // None of these lines presents a sheet, so they can take the journal's ink.
        Group {
            if working != nil { ProgressView("Looking it up…") }
            if let notice { Text(notice).foregroundStyle(.secondary) }
            if !messages.isEmpty { offline.buttonStyle(.bordered).disabled(working != nil) }
            Text(reason).font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .sproutAskInk()
    }

    // At large sizes this scrolls with the conversation, leaving space to reach every action.
    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            SproutWhereItGoes(line: String(localized: "Sprout looks things up herself here, on this device."),
                              showingList: $showingSentList)
            TextField("Ask Sprout", text: $draft, axis: .vertical)
                .accessibilityLabel("Ask Sprout")
                .textFieldStyle(.roundedBorder).lineLimit(1...4)
                .focused($draftFocused)
                .accessibilityIdentifier("planet-chat-draft")
            if let working {
                Button("Stop response") { working.cancel() }
            } else {
                Button("Send", action: send).disabled(empty)
            }
        }
    }

    private func choose(_ starter: SproutStarter) {
        switch starter.tap {
        case .begin:
            draft = starter.beginning
            draftFocused = true
        case .ask(let signpost):
            answer(starter.words, signpost)
        }
    }

    private func send() {
        let question = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, working == nil else { return }
        // A reminder request needs no model either, as in the chat with one.
        if !sample, let request = ReminderRequest(question, playerLanguage: PlayerLanguage.identifier) {
            draft = ""
            notice = nil
            messages.append(JournalMessage(speaker: "You", text: question, permitsJournalSave: false, localReminder: true))
            working = Task { @MainActor in
                defer { working = nil }
                let answer = await SproutReminders.answer(request, language: gameNames.code)
                messages.append(JournalMessage(speaker: "Sprout", text: answer, permitsJournalSave: false,
                                               localReminder: true))
            }
            return
        }
        guard let signpost = SproutSignpost(question, playerLanguage: PlayerLanguage.identifier) else {
            // The words lead nowhere the app knows. They stay in the field.
            notice = String(localized: "I can’t answer that one by myself. Your question is still in the field.")
            return
        }
        answer(question, signpost)
    }

    private func answer(_ question: String, _ signpost: SproutSignpost) {
        guard working == nil else { return }
        notice = nil
        messages.append(JournalMessage(speaker: "You", text: question, permitsJournalSave: false))
        if draft.trimmingCharacters(in: .whitespacesAndNewlines) == question { draft = "" }
        working = Task { @MainActor in
            defer { working = nil }
            if session == nil { session = try? await desk.open() }
            let outcome = await desk.answer(signpost, session: session)
            guard !Task.isCancelled else {
                if draft.isEmpty { draft = question }
                return
            }
            messages.append(outcome.message)
            // Led to a place without an answer: the question goes back into the field.
            if !outcome.answered, draft.isEmpty { draft = question }
        }
    }
}
