import SwiftUI
import UIKit

/// What a guide page helps with. The stamp on its sky card tells the pages apart at a glance.
enum GuidePageKind {
    case cooking, catching, shopping, tonight, gallery
    case voyage, neighbors, growing, season, daily, collecting, making, reference

    var symbol: String {
        switch self {
        case .cooking: "fork.knife"
        case .catching: "fish"
        case .shopping: "bag"
        case .tonight: "moon.stars"
        case .gallery: "building.columns"
        case .voyage: "sailboat"
        case .neighbors: "gift"
        case .growing: "leaf"
        case .season: "calendar"
        case .daily: "checklist"
        case .collecting: "rosette"
        case .making: "hammer"
        case .reference: "book"
        }
    }

    /// The pages about this evening sit under the late sky.
    var lateSky: Bool { self == .tonight || self == .voyage }
}

/// Paper and ink by day. In the dark appearance the page is the night sky and the ink is paper.
enum GuidePagePalette {
    private static func adaptive(_ light: UIColor, _ dark: UIColor) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }

    private static let paperTone = UIColor(red: 1, green: 245.0 / 255, blue: 214.0 / 255, alpha: 1)
    private static let inkTone = UIColor(red: 0.23, green: 0.14, blue: 0.22, alpha: 1)
    private static let honeyTone = UIColor(red: 1, green: 0.83, blue: 0.42, alpha: 1)

    static let ground = adaptive(paperTone, UIColor(red: 14.0 / 255, green: 18.0 / 255, blue: 48.0 / 255, alpha: 1))
    /// The slip a group of rows sits on.
    static let slip = adaptive(UIColor(red: 1, green: 252.0 / 255, blue: 242.0 / 255, alpha: 1),
                               UIColor(red: 33.0 / 255, green: 41.0 / 255, blue: 90.0 / 255, alpha: 1))
    static let ink = adaptive(inkTone, paperTone)
    /// Supporting text. Readable at footnote size on the slip and on the ground in both appearances.
    static let quiet = adaptive(inkTone.withAlphaComponent(0.74), paperTone.withAlphaComponent(0.78))
    /// Plain buttons, links and switches. Honey is too light to read on paper, so the day colour is the horizon's teal.
    static let action = adaptive(UIColor(red: 0.08, green: 0.34, blue: 0.39, alpha: 1), honeyTone)
    static let rule = adaptive(inkTone.withAlphaComponent(0.14), paperTone.withAlphaComponent(0.16))
    /// The highlighter stroke behind a handwritten heading.
    static let mark = adaptive(honeyTone.withAlphaComponent(0.85), honeyTone.withAlphaComponent(0.32))
    /// The honey note keeps its colour in both appearances, like the paper slip of an answer card.
    static let note = Color(red: 1, green: 230.0 / 255, blue: 168.0 / 255)
    /// The slip of the row that is open beside its list. A solid colour, so the words on it keep their contrast.
    static let chosen = adaptive(UIColor(red: 1, green: 230.0 / 255, blue: 168.0 / 255, alpha: 1),
                                 UIColor(red: 62.0 / 255, green: 76.0 / 255, blue: 144.0 / 255, alpha: 1))
    static let skyEdge = adaptive(.clear, UIColor.white.withAlphaComponent(0.25))
    /// The red ink of a row's “still needed” stamp. Readable on the slip in both appearances.
    static let stampRed = adaptive(UIColor(red: 0.69, green: 0.20, blue: 0.16, alpha: 1),
                                   UIColor(red: 1, green: 0.66, blue: 0.58, alpha: 1))
}

private struct OnGuidePageKey: EnvironmentKey {
    static let defaultValue = false
}

private struct GuideRowInsetsKey: EnvironmentKey {
    static let defaultValue: EdgeInsets? = nil
}

extension EnvironmentValues {
    /// The margin a list gives its headings along with its rows. Without one, a heading keeps the list's own.
    var guideRowInsets: EdgeInsets? {
        get { self[GuideRowInsetsKey.self] }
        set { self[GuideRowInsetsKey.self] = newValue }
    }

    /// A section shared with a page that is still a plain list reads this to keep that page's look.
    var onGuidePage: Bool {
        get { self[OnGuidePageKey.self] }
        set { self[OnGuidePageKey.self] = newValue }
    }
}

// Each block takes its words either as a key to translate or as text that is already in the player's language,
// such as a catalogue name. The second form is marked disfavoured, as SwiftUI marks its own, so that a plain
// literal like `GuideHeading("Bond")` is a key and reaches the string catalogue.

extension Font {
    /// The journal's handwriting, for headings. Amounts, prices and times stay in the system typeface.
    static var guideHand: Font { .custom("ShantellSansNormal-Regular", size: 19, relativeTo: .headline) }
    /// The line that answers the page's question. The same weight as an answer card's headline.
    static var guideAnswerLead: Font { .system(.title3, design: .rounded, weight: .bold) }
}

/// A guide page in the journal's look: a list on paper under a small piece of night sky.
///
/// It stays a list, so pickers, fields, links, swipe actions and VoiceOver behave as they do on a plain page.
struct GuidePage<Content: View>: View {
    private let kind: GuidePageKind
    private let title: Text
    private let besideIndex: Bool
    private let content: Content
    /// The bar repeats the title only once the sky card has scrolled away.
    @State private var skyVisible = true

    /// `besideIndex` is for a page shown next to the list it was chosen from, as on iPad. That list keeps the title bar.
    init(_ kind: GuidePageKind, title: LocalizedStringKey, besideIndex: Bool = false, @ViewBuilder content: () -> Content) {
        self.kind = kind
        self.title = Text(title)
        self.besideIndex = besideIndex
        self.content = content()
    }

    /// A title that is already in the player's language, such as a recipe's name.
    @_disfavoredOverload
    init<Title: StringProtocol>(_ kind: GuidePageKind, title: Title, besideIndex: Bool = false,
                                @ViewBuilder content: () -> Content) {
        self.kind = kind
        self.title = Text(title)
        self.besideIndex = besideIndex
        self.content = content()
    }

    var body: some View {
        List {
            Section {
                GuideSkyCard(kind: kind, title: title)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .onAppear { skyVisible = true }
                    .onDisappear { skyVisible = false }
            }
            content
                .listRowBackground(GuidePagePalette.slip)
                .listRowSeparatorTint(GuidePagePalette.rule)
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        // The paper reaches the edges of an iPad page while the rows keep their reading column.
        .tabletReadingWidth(onSky: true)
        .modifier(GuidePageChrome(title: title, skyVisible: skyVisible, ownsBar: !besideIndex))
    }
}

/// A guide page that reads as a column of text and cards rather than as rows, such as the game calendar.
///
/// It takes the page's `ScrollView` place. The column inside keeps its own width and padding.
struct GuideReadingPage<Content: View>: View {
    private let kind: GuidePageKind
    private let title: Text
    private let content: Content
    @State private var skyVisible = true

    init(_ kind: GuidePageKind, title: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.kind = kind
        self.title = Text(title)
        self.content = content()
    }

    /// A title that is already in the player's language, such as a table's name.
    @_disfavoredOverload
    init<Title: StringProtocol>(_ kind: GuidePageKind, title: Title, @ViewBuilder content: () -> Content) {
        self.kind = kind
        self.title = Text(title)
        self.content = content()
    }

    var body: some View {
        ScrollView {
            // A lazy stack reports when the sky card has scrolled away. The column below it is one child.
            LazyVStack(spacing: 0) {
                GuideSkyCard(kind: kind, title: title)
                    .frame(maxWidth: 720)
                    .padding([.horizontal, .top])
                    .onAppear { skyVisible = true }
                    .onDisappear { skyVisible = false }
                content
            }
        }
        .modifier(GuidePageChrome(title: title, skyVisible: skyVisible, ownsBar: true))
    }
}

/// One slip of paper on a reading page, for what belongs together there. A list page gets the same from its sections.
struct GuidePaper<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) { content }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(GuidePagePalette.slip, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

/// The words of a link or a button on a slip of a reading page, with its sign at the end of the line.
/// A list page draws the same row itself.
struct GuidePaperRow: View {
    private let title: Text
    private let symbol: String

    init(_ key: LocalizedStringKey, symbol: String = "chevron.right") {
        title = Text(key)
        self.symbol = symbol
    }

    @_disfavoredOverload
    init<Words: StringProtocol>(_ words: Words, symbol: String = "chevron.right") {
        title = Text(words)
        self.symbol = symbol
    }

    var body: some View {
        HStack {
            title.multilineTextAlignment(.leading)
            Spacer(minLength: 8)
            Image(systemName: symbol).font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary).accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, minHeight: 44)
        .contentShape(Rectangle())
    }
}

extension View {
    /// Keep this part's type out of the page around it. Swift works through a page's whole type on the main
    /// thread, and a real phone gives that thread 1 MB of stack. Unsealed, the first page used it up on opening.
    func sealed() -> AnyView { AnyView(self) }
}

/// A link that makes its page when its row is shown. A `NavigationLink` holds the whole page as a value, and a
/// list copies all its links on the stack several times while it opens. Use this one for the links in a long list.
struct RoomLink<Page: View, Words: View>: View {
    private let page: () -> Page
    private let words: Words

    init(@ViewBuilder page: @escaping () -> Page, @ViewBuilder label: () -> Words) {
        self.page = page
        words = label()
    }

    var body: some View { NavigationLink(destination: page) { words } }
}

extension RoomLink where Words == Text {
    init(_ title: LocalizedStringKey, @ViewBuilder page: @escaping () -> Page) {
        self.init(page: page) { Text(title) }
    }
}

/// Rows that a list builds in their own turn. Written straight into a long list, all their values become part of the
/// list's own value, and the list copies that on the stack while it opens.
struct LateRows<Rows: View>: View {
    @ViewBuilder let rows: () -> Rows

    var body: some View { rows() }
}

/// A working room of the book in the guide pages' colours: the journal, the play plan, the Market and their pages.
///
/// It takes the place of the room's `List` or `Form` and stays a list, so search, selection, swipe actions and
/// VoiceOver behave as they did. A room has no sky card, because the book already shows the sky beside or above it,
/// and it keeps its own title bar and toolbar.
struct GuideRoom<Content: View>: View {
    private let readingColumn: Bool
    private let plain: Bool
    private let content: Content

    /// `readingColumn` keeps the rows in their reading column on iPad while the ground reaches the edges.
    /// `plain` is for a list that is a room only some of the time, as the Almanac is while it is the phone's cover.
    init(readingColumn: Bool = false, plain: Bool = false, @ViewBuilder content: () -> Content) {
        self.readingColumn = readingColumn
        self.plain = plain
        self.content = content()
    }

    var body: some View {
        let onSky = GuideLook.rooms && !plain
        let list = List {
            if onSky {
                content
                    .listRowBackground(GuidePagePalette.slip)
                    .listRowSeparatorTint(GuidePagePalette.rule)
                    // The ink and the tint sit on the rows and not on the list. A sheet takes the colours of the view
                    // that presents it, and white words on a honey button could not be read at night.
                    // Text marked secondary takes the quiet ink, as on a guide page.
                    .foregroundStyle(GuidePagePalette.ink, GuidePagePalette.quiet)
                    .tint(GuidePagePalette.action)
                    .environment(\.onGuidePage, true)
            } else {
                content
                    // The phone's cover has its sky behind the rows.
                    .listRowBackground(plain ? Color.clear : nil)
                    .environment(\.onGuidePage, false)
            }
        }
        Group {
            if readingColumn {
                list.tabletReadingWidth(onSky: onSky)
            } else {
                list
            }
        }
        .modifier(GuideRoomGround(plain: plain))
    }
}

/// The ground of a room. It sets no colours for what stands on it, so nothing follows into a sheet.
private struct GuideRoomGround: ViewModifier {
    var plain = false

    func body(content: Content) -> some View {
        if GuideLook.rooms && GuideLook.roomGround && !plain {
            content
                .scrollContentBackground(.hidden)
                .background { GuidePageGround().ignoresSafeArea() }
        } else {
            content
        }
    }
}

extension View {
    /// The ground behind what stands around a room's list: a picker above it, the page beside it on iPad,
    /// the line shown while it loads. The list paints the same ground over its own part.
    func guideRoomGround() -> some View {
        modifier(GuideRoomGround())
    }

    /// A row that can be the chosen one, as a journal page is while it is read beside its list on iPad.
    func guideRoomRow(chosen: Bool) -> some View {
        let onSky: Color? = chosen ? GuidePagePalette.chosen : GuidePagePalette.slip
        let plain: Color? = chosen ? Color.accentColor.opacity(0.18) : nil
        return listRowBackground(GuideLook.rooms ? onSky : plain)
    }

    /// Words that keep the ink: a row's own words inside a button, which would take the colour of an action,
    /// and a line that stands beside the list.
    @ViewBuilder func guideRoomInk() -> some View {
        if GuideLook.rooms {
            foregroundStyle(GuidePagePalette.ink, GuidePagePalette.quiet)
        } else {
            foregroundStyle(Color.primary)
        }
    }

    /// A control that stands beside the list takes the room's colour for an action.
    func guideRoomTint() -> some View {
        tint(GuideLook.rooms ? GuidePagePalette.action : nil)
    }

    /// The one filled button of a room. The system's filled button writes white on the tint, which is honey at night.
    @ViewBuilder func guideRoomMainButton() -> some View {
        if GuideLook.rooms {
            buttonStyle(GuideMainButtonStyle())
        } else {
            buttonStyle(.borderedProminent)
        }
    }
}

/// The paper, the ink, the tint and the title bar that every guide page shares.
private struct GuidePageChrome: ViewModifier {
    let title: Text
    let skyVisible: Bool
    /// False for a page beside the list it was chosen from. That list names the screen.
    let ownsBar: Bool

    func body(content: Content) -> some View {
        let page = content
            .background { GuidePageGround().ignoresSafeArea() }
            // Text marked secondary anywhere on the page takes the quiet ink, which stays readable on paper.
            .foregroundStyle(GuidePagePalette.ink, GuidePagePalette.quiet)
            .tint(GuidePagePalette.action)
            .environment(\.onGuidePage, true)
        if ownsBar {
            page
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        title.font(.headline)
                            .foregroundStyle(GuidePagePalette.ink)
                            .opacity(skyVisible ? 0 : 1)
                            .accessibilityHidden(true)
                    }
                }
        } else {
            page
        }
    }
}

/// The page's name over the night sky, with the planet and the stamp of what the page helps with.
private struct GuideSkyCard: View {
    let kind: GuidePageKind
    let title: Text
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        Group {
            if textSize.isAccessibilitySize {
                // The artwork steps aside so the name keeps the full width.
                VStack(alignment: .leading, spacing: 10) {
                    GuideStamp(symbol: kind.symbol)
                    name
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(spacing: 6) {
                    name.padding(.leading, 18).padding(.vertical, 16)
                    Spacer(minLength: 0)
                    artwork
                }
                .frame(minHeight: 96)
            }
        }
        .background {
            (kind.lateSky ? OrbitPalette.lateSky : OrbitPalette.sky)
                .overlay { GuideStars(count: 23, spread: 0.55) }
        }
        .clipShape(shape)
        .overlay { shape.strokeBorder(GuidePagePalette.skyEdge).allowsHitTesting(false) }
    }

    private var name: some View {
        title.font(.system(.title, design: .serif, weight: .semibold))
            .foregroundStyle(.white)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    /// The home's planet rising at the corner, with the stamp where the orbit ring comes round.
    private var artwork: some View {
        let planet = CGPoint(x: 111, y: 91)
        return ZStack {
            ring(front: false).position(planet)
            Image("OrbitWorld").resizable().scaledToFit()
                .frame(width: 150, height: 150)
                .position(planet)
            ring(front: true).position(planet)
            GuideStamp(symbol: kind.symbol).position(x: 14, y: 38)
        }
        .frame(width: 150, height: 96)
        .accessibilityHidden(true)
    }

    private func ring(front: Bool) -> some View {
        Ellipse().stroke(Color(red: 1, green: 0.83, blue: 0.50).opacity(front ? 0.92 : 0.55), lineWidth: 1.5)
            .frame(width: 250, height: 96)
            .mask(alignment: front ? .bottom : .top) { Rectangle().frame(height: 49) }
            .rotationEffect(.degrees(16))
    }
}

private struct GuideStamp: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(OrbitPalette.honeyInk)
            .frame(width: 44, height: 44)
            .background(OrbitPalette.honey, in: Circle())
            .accessibilityHidden(true)
    }
}

/// The dot grid of a journal page by day. At night the same ground carries stars.
private struct GuidePageGround: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GuidePagePalette.ground.overlay {
            if scheme == .dark {
                GuideStars(count: 46, spread: 0.97)
            } else {
                Canvas { context, size in
                    let dot = HarvestSlipPalette.ink.opacity(0.13)
                    var y: CGFloat = 6
                    while y < size.height {
                        var x: CGFloat = 11
                        while x < size.width {
                            context.fill(Path(ellipseIn: CGRect(x: x - 1.1, y: y - 1.1, width: 2.2, height: 2.2)), with: .color(dot))
                            x += 22
                        }
                        y += 22
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }
}

/// The same scattered stars as the home's sky. Their places are fixed, so nothing moves.
private struct GuideStars: View {
    let count: Int
    /// How far down the stars reach, as a share of the height.
    let spread: Double

    var body: some View {
        Canvas { context, size in
            for index in 0..<count {
                let x = size.width * (0.05 + Double((index * 37) % 91) / 100)
                let y = size.height * (0.03 + spread * Double((index * 23) % 97) / 100)
                let bright = index.isMultiple(of: 7)
                let radius = bright ? 1.6 : 0.8
                context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: radius * 2, height: radius * 2)),
                             with: .color(.white.opacity(bright ? 0.65 : 0.28)))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A section's heading in the journal's handwriting.
///
/// A heading that carries a count or a range keeps the system typeface: pass `figures: true`.
/// On a page that is still a plain list it is that list's ordinary heading.
struct GuideHeading: View {
    private let text: Text
    private let figures: Bool
    @ScaledMetric(relativeTo: .headline) private var stroke: CGFloat = 9
    @Environment(\.onGuidePage) private var onGuidePage
    @Environment(\.guideRowInsets) private var rowInsets

    init(_ key: LocalizedStringKey, figures: Bool = false) {
        text = Text(key)
        self.figures = figures
    }

    /// A heading that is already in the player's language, such as a group the catalogue names.
    @_disfavoredOverload
    init<Words: StringProtocol>(_ words: Words, figures: Bool = false) {
        text = Text(words)
        self.figures = figures
    }

    var body: some View {
        if !onGuidePage {
            text.listRowInsets(rowInsets)
        } else if figures {
            text.font(.subheadline.weight(.semibold)).monospacedDigit()
                .foregroundStyle(GuidePagePalette.quiet)
                .textCase(nil)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            text.font(.guideHand)
                .foregroundStyle(GuidePagePalette.ink)
                .textCase(nil)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 3)
                .background(alignment: .bottom) {
                    GuidePagePalette.mark.frame(height: stroke).padding(.bottom, 2)
                }
        }
    }
}

/// A link's name with the glyph of where it leads. The glyph steps aside at accessibility sizes.
struct GuideLinkLabel: View {
    private let title: Text
    private let symbol: String
    @Environment(\.dynamicTypeSize) private var textSize

    init(_ key: LocalizedStringKey, symbol: String) {
        title = Text(key)
        self.symbol = symbol
    }

    var body: some View {
        if textSize.isAccessibilitySize {
            title
        } else {
            Label { title } icon: { Image(systemName: symbol).accessibilityHidden(true) }
        }
    }
}

/// The one main action of a page: the honey button from the home.
struct GuideMainButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration)
    }

    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            configuration.label
                .font(.headline)
                .multilineTextAlignment(.center)
                .foregroundStyle(OrbitPalette.honeyInk)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(OrbitPalette.honey, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
                .contentShape(Rectangle())
        }
    }
}

/// The line that answers the page's question, with what qualifies it, on a honey note in both appearances.
///
/// It is one row. Its texts stay separate for VoiceOver and for tests that look for the exact line.
struct GuideAnswer<Details: View>: View {
    private let lead: Text
    private let details: Details

    init(_ lead: LocalizedStringKey, @ViewBuilder details: () -> Details) {
        self.lead = Text(lead)
        self.details = details()
    }

    /// An answer that is already in the player's language, such as a count the planner wrote.
    @_disfavoredOverload
    init<Words: StringProtocol>(_ lead: Words, @ViewBuilder details: () -> Details) {
        self.lead = Text(lead)
        self.details = details()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            lead.font(.guideAnswerLead).monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
            details
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        // Paper ink on honey in both appearances, like an answer card.
        .foregroundStyle(HarvestSlipPalette.ink, HarvestSlipPalette.quietInk)
        .tint(HarvestSlipPalette.ink)
        .background(GuidePagePalette.note, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .listRowInsets(EdgeInsets(top: 2, leading: 2, bottom: 2, trailing: 2))
        .listRowBackground(GuidePagePalette.note)
        .listRowSeparator(.hidden)
    }
}

extension GuideAnswer where Details == EmptyView {
    init(_ lead: LocalizedStringKey) {
        self.init(lead) { EmptyView() }
    }

    @_disfavoredOverload
    init<Words: StringProtocol>(_ lead: Words) {
        self.init(lead) { EmptyView() }
    }
}

/// A section under a handwritten heading: the short form of `Section { … } header: { GuideHeading(…) }`.
struct GuideSection<Content: View, Footer: View>: View {
    private let heading: GuideHeading
    private let content: Content
    private let footer: Footer

    init(_ key: LocalizedStringKey, figures: Bool = false,
         @ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer) {
        heading = GuideHeading(key, figures: figures)
        self.content = content()
        self.footer = footer()
    }

    /// A heading that is already in the player's language.
    @_disfavoredOverload
    init<Words: StringProtocol>(_ words: Words, figures: Bool = false,
                                @ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer) {
        heading = GuideHeading(words, figures: figures)
        self.content = content()
        self.footer = footer()
    }

    var body: some View {
        Section { content } header: { heading } footer: { footer }
    }
}

extension GuideSection where Footer == EmptyView {
    init(_ key: LocalizedStringKey, figures: Bool = false, @ViewBuilder content: () -> Content) {
        self.init(key, figures: figures, content: content) { EmptyView() }
    }

    @_disfavoredOverload
    init<Words: StringProtocol>(_ words: Words, figures: Bool = false, @ViewBuilder content: () -> Content) {
        self.init(words, figures: figures, content: content) { EmptyView() }
    }
}

/// The parts of the look that can each be taken out here, without touching a page.
enum GuideLook {
    /// `false` gives the journal, the play plan, the Market and the other working rooms their plain lists back.
    /// The guide pages keep their look.
    static let rooms = false
    /// `false` leaves a room's slips, ink and tint and takes the ground away from behind them. Inside the book the
    /// slips then stand on the book's own blue panel, and elsewhere on the system's background.
    static let roomGround = true
    /// `false` gives every condition its own picker row again, as at the largest text sizes.
    static let conditionsTwoByTwo = true
    /// `false` removes the small stamp in front of a row. The headings above the rows keep saying the same.
    static let rowStamps = true
}

private struct GuideConditionsInGridKey: EnvironmentKey {
    static let defaultValue = false
}

private extension EnvironmentValues {
    var guideConditionsInGrid: Bool {
        get { self[GuideConditionsInGridKey.self] }
        set { self[GuideConditionsInGridKey.self] = newValue }
    }
}

/// The choices that set a page's question, two by two, so the answer starts higher on the screen.
///
/// At accessibility text sizes, and on a page that is still a plain list, each choice is an ordinary picker row.
struct GuideConditions<Content: View>: View {
    private let content: Content
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.onGuidePage) private var onGuidePage

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        if GuideLook.conditionsTwoByTwo && onGuidePage && !textSize.isAccessibilitySize {
            let column = GridItem(.flexible(), spacing: 12, alignment: .topLeading)
            LazyVGrid(columns: [column, column], alignment: .leading, spacing: 2) { content }
                .environment(\.guideConditionsInGrid, true)
                .padding(.vertical, 2)
        } else {
            content
        }
    }
}

/// One choice among a page's conditions, where leaving it open is a choice too, such as **Any** season.
struct GuideCondition<Choice: Hashable>: View {
    private let title: LocalizedStringKey
    @Binding private var selection: Choice?
    private let unset: LocalizedStringKey
    private let choices: [Choice]
    private let name: (Choice) -> Text
    @Environment(\.guideConditionsInGrid) private var inGrid

    init(_ title: LocalizedStringKey, selection: Binding<Choice?>, unset: LocalizedStringKey,
         choices: [Choice], name: @escaping (Choice) -> Text) {
        self.title = title
        _selection = selection
        self.unset = unset
        self.choices = choices
        self.name = name
    }

    var body: some View {
        if inGrid {
            // The cell is one control. Its name is read first and its value second, like a picker row.
            Menu {
                picker.pickerStyle(.inline).labelsHidden()
            } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.caption).foregroundStyle(GuidePagePalette.quiet)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        chosen.font(.body.weight(.semibold))
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(GuidePagePalette.action)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(Text(title))
            .accessibilityValue(chosen)
        } else {
            picker
        }
    }

    private var chosen: Text {
        selection.map(name) ?? Text(unset)
    }

    private var picker: some View {
        Picker(title, selection: $selection) {
            Text(unset).tag(Choice?.none)
            ForEach(choices, id: \.self) { choice in name(choice).tag(Optional(choice)) }
        }
    }
}

/// What a planet's notes say about a row.
enum GuideMark {
    case needed, unmarked, yours

    var symbol: String {
        switch self {
        case .needed: "exclamationmark"
        case .unmarked: "questionmark"
        case .yours: "checkmark"
        }
    }

    fileprivate var ink: Color {
        switch self {
        case .needed: GuidePagePalette.stampRed
        case .unmarked: GuidePagePalette.quiet
        case .yours: GuidePagePalette.action
        }
    }
}

/// A row with a small ink stamp in front that says where it stands: still needed, no mark yet or already there.
///
/// The stamps differ in sign and outline as well as in colour, and each is read aloud with the words it is given.
/// At accessibility text sizes the stamp steps aside like the other glyphs, and the row keeps the full width.
struct GuideStampedRow<Content: View>: View {
    private let mark: GuideMark?
    private let spoken: String
    private let content: Content
    @ScaledMetric(relativeTo: .headline) private var size: CGFloat = 26
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.onGuidePage) private var onGuidePage

    /// `spoken` is what VoiceOver says for the stamp, such as the heading of the row's group.
    init(_ mark: GuideMark?, spoken: String, @ViewBuilder content: () -> Content) {
        self.mark = mark
        self.spoken = spoken
        self.content = content()
    }

    var body: some View {
        if let mark, GuideLook.rowStamps, onGuidePage, !textSize.isAccessibilitySize {
            HStack(alignment: .top, spacing: 10) {
                stamp(mark)
                    .padding(.top, 1)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(spoken)
                    .accessibilityAddTraits(.isImage)
                content
            }
        } else {
            content
        }
    }

    private func stamp(_ mark: GuideMark) -> some View {
        let ink = mark.ink
        return Image(systemName: mark.symbol)
            .font(.system(size: size * 0.46, weight: .bold))
            .foregroundStyle(mark == .yours ? GuidePagePalette.slip : ink)
            .frame(width: size, height: size)
            .background {
                switch mark {
                case .needed: Circle().strokeBorder(ink, lineWidth: 1.6)
                case .unmarked: Circle().strokeBorder(ink, style: StrokeStyle(lineWidth: 1.4, dash: [3, 3]))
                case .yours: Circle().fill(ink)
                }
            }
            .rotationEffect(.degrees(-7))
    }
}

/// A planner's line whose facts are joined by “ · ”, set so that the name, the price and the rest are easy to tell apart.
///
/// The words and their order stay as the planner wrote them, and VoiceOver reads the line as one sentence.
/// The second fact stands apart as the price when it names the game's currency. A line with one fact is plain text.
struct GuideFactLine: View {
    private let line: String
    private let name: String
    private let price: String?
    private let rest: String

    /// `money` is the currency's name in the player's game language, such as Dough.
    init(_ line: String, money: String) {
        self.line = line
        var facts = line.components(separatedBy: " · ")
        name = facts.removeFirst()
        if let second = facts.first, second.contains(money) {
            price = second
            facts.removeFirst()
        } else {
            price = nil
        }
        rest = facts.joined(separator: " · ")
    }

    var body: some View {
        if price == nil && rest.isEmpty {
            Text(line)
        } else {
            VStack(alignment: .leading, spacing: 3) {
                if let price {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            nameText.lineLimit(1)
                            Spacer(minLength: 0)
                            priceText(price).lineLimit(1)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            nameText
                            priceText(price)
                        }
                    }
                } else {
                    nameText
                }
                if !rest.isEmpty {
                    Text(rest).font(.footnote).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(line)
            .accessibilityAddTraits(.isStaticText)
        }
    }

    private var nameText: some View {
        Text(name).font(.body.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
    }

    private func priceText(_ price: String) -> some View {
        Text(price).font(.subheadline.weight(.semibold)).monospacedDigit()
            .fixedSize(horizontal: false, vertical: true)
    }
}

extension View {
    /// Keeps Save and Close in reach. On an iPhone Duo the bar otherwise empties while a longer page scrolls down,
    /// also when the keyboard moves it. A list below an emptied bar loses its side margins as well.
    @ViewBuilder func barStays() -> some View {
        if #available(iOS 27, *) {
            toolbarMinimizationBehavior(.never, for: .navigationBar)
        } else {
            self
        }
    }
}
