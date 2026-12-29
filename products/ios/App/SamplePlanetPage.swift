import PlanetCore
import SwiftUI
import UIKit

/// Where a link on the sample planet leads once the visitor leaves it.
enum SampleLeave {
    /// A room of the book, as the sample visit's dock offers.
    case room(FirstMoveView.SampleExit)
    /// The game's own sign-in, to bring in one's own planet.
    case findPlanet
    /// A first page in the personal journal.
    case writePage
}

/// The made-up life of the sample planet: a journal page with the picture drawn for it, a Neighbor and a dish.
///
/// Nothing here is stored. The Neighbor and the dish are the bundled examples that the gift guide and the
/// recipe guide already practise with, so the page shows what those screens will show.
enum SamplePlanetStory {
    /// Yesterday evening, so the page always reads as something that just happened.
    static func page(at now: Date = .now) -> MemoryPage {
        let calendar = Calendar.current
        let evening = calendar.startOfDay(for: now).addingTimeInterval(18 * 3600)
        return MemoryPage.shownOnly(
            title: String(localized: "First lights at Lantern Cove"),
            playerText: String(localized: "I marked the cove on my map when the lanterns came on. I stayed until the last one was lit."),
            agentNote: String(localized: "The path home starts at the plum trees. You wanted to bring Wheat for a loaf next time."),
            pictures: ["lantern-cove"],
            happenedAt: calendar.date(byAdding: .day, value: -1, to: evening) ?? evening,
            place: String(localized: "Lantern Cove"))
    }

    /// The first bundled practice Neighbor and the gift they like best.
    static let neighbor: NeighborGuide.Visit? = {
        guard let data = try? sampleCalendar() else { return nil }
        return try? NeighborGuide.sampleVisits(from: data).first
    }()

    /// The first bundled practice dish.
    static let dish: SavedRecipe? = try? SavedRecipe.sampleRecipes().first

    /// The shape of the band of the picture that the card on the sample planet shows: its width over its height.
    static let cardBand: CGFloat = 720.0 / 264

    /// Lantern Cove at dusk, drawn for the journal page. It is made of plain shapes and uses no game artwork.
    static let lanternCove: UIImage = {
        let size = CGSize(width: 720, height: 400)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { canvas in
            let context = canvas.cgContext
            func fill(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) {
                UIColor(red: red, green: green, blue: blue, alpha: alpha).setFill()
            }
            func oval(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) {
                context.fillEllipse(in: CGRect(x: x, y: y, width: width, height: height))
            }
            func lantern(_ x: CGFloat, _ y: CGFloat, post: CGFloat, glow: CGFloat) {
                fill(0.16, 0.12, 0.16)
                context.fill(CGRect(x: x - 1.5, y: y, width: 3, height: post))
                fill(1, 0.81, 0.36, 0.16)
                oval(x - glow, y - glow, glow * 2, glow * 2)
                fill(1, 0.81, 0.36, 0.34)
                oval(x - glow * 0.55, y - glow * 0.55, glow * 1.1, glow * 1.1)
                fill(1, 0.86, 0.50)
                oval(x - glow * 0.27, y - glow * 0.27, glow * 0.54, glow * 0.54)
            }

            // The opening screen's sky: night above, the teal horizon below.
            let colors = [UIColor(red: 0.07, green: 0.09, blue: 0.22, alpha: 1).cgColor,
                          UIColor(red: 0.16, green: 0.22, blue: 0.44, alpha: 1).cgColor,
                          UIColor(red: 0.16, green: 0.42, blue: 0.50, alpha: 1).cgColor] as CFArray
            if let sky = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.55, 1]) {
                context.drawLinearGradient(sky, start: .zero, end: CGPoint(x: 0, y: 260), options: [.drawsAfterEndLocation])
            }
            for index in 0..<26 {
                let x = 720 * (0.03 + Double((index * 37) % 95) / 100)
                let y = 190 * (0.04 + Double((index * 23) % 89) / 100)
                let bright = index.isMultiple(of: 6)
                fill(1, 1, 1, bright ? 0.7 : 0.32)
                oval(x, y, bright ? 3.4 : 1.8, bright ? 3.4 : 1.8)
            }
            // The moon hangs low enough to stay inside the band that the sample planet's card shows.
            fill(1, 0.96, 0.84, 0.14)
            oval(96, 78, 76, 76)
            fill(1, 0.96, 0.84)
            oval(112, 94, 44, 44)

            // The far shore with its two first lights, and the water that carries them.
            fill(0.09, 0.19, 0.31)
            oval(-150, 196, 560, 190)
            fill(0.06, 0.22, 0.32)
            context.fill(CGRect(x: 0, y: 262, width: 720, height: 138))
            lantern(118, 232, post: 20, glow: 15)
            lantern(214, 222, post: 22, glow: 15)
            fill(1, 0.81, 0.36, 0.38)
            for (x, y, width) in [(96.0, 288.0, 46.0), (104.0, 306.0, 30.0), (194.0, 282.0, 42.0), (202.0, 300.0, 26.0), (150.0, 330.0, 60.0)] {
                context.fill(CGRect(x: x, y: y, width: width, height: 3))
            }

            // The near bank, the path and the plum tree where the way home starts.
            fill(0.10, 0.27, 0.25)
            oval(270, 256, 660, 320)
            context.setStrokeColor(UIColor(red: 1, green: 0.96, blue: 0.84, alpha: 0.30).cgColor)
            context.setLineWidth(9)
            context.setLineCap(.round)
            context.move(to: CGPoint(x: 720, y: 352))
            context.addCurve(to: CGPoint(x: 372, y: 300), control1: CGPoint(x: 610, y: 372), control2: CGPoint(x: 470, y: 296))
            context.strokePath()
            fill(0.22, 0.15, 0.14)
            context.fill(CGRect(x: 604, y: 176, width: 13, height: 96))
            fill(0.11, 0.31, 0.25)
            oval(546, 88, 124, 108)
            fill(0.15, 0.38, 0.30)
            oval(582, 70, 100, 92)
            fill(0.72, 0.45, 0.80)
            for (x, y) in [(578.0, 150.0), (624.0, 128.0), (604.0, 170.0), (652.0, 148.0), (640.0, 98.0)] {
                oval(x, y, 10, 13)
            }
            lantern(392, 262, post: 36, glow: 24)
            lantern(476, 268, post: 38, glow: 26)
            lantern(556, 286, post: 40, glow: 28)
        }
    }()
}

private extension Font {
    /// Sprout's note on a journal page, in the journal's handwriting.
    static var sampleNote: Font { .custom("ShantellSansNormal-Regular", size: 16, relativeTo: .subheadline) }
}

/// The salutation of the opening screen, addressed to the sample planet by its name.
/// The line under it says that the planet is made up and that nothing is kept.
struct SamplePlanetGreeting: View {
    let planetName: String?
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: 14))
        layout {
            Image("OrbitWorld").resizable().scaledToFit().frame(width: 84, height: 84)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(planetName.map { String(localized: "Dear \($0),") } ?? String(localized: "Dear sample planet,"))
                    .font(.system(.title2, design: .serif, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text("A made-up little planet for looking around. Nothing you try here is kept.")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.86))
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: .leading)
        .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }
}

/// A page from the sample's journal, lying on the sky as paper. It is the row's own slip.
///
/// The paper keeps its colours in both appearances, like the honey note of an answer.
struct SampleJournalCard: View {
    let page: MemoryPage
    let picture: UIImage
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // At the largest sizes the words take the room, as the artwork of a sky card steps aside.
            if !textSize.isAccessibilitySize {
                // The middle band of the picture at any width: the moon, the lanterns and the plum tree.
                Color.clear.aspectRatio(SamplePlanetStory.cardBand, contentMode: .fit)
                    .overlay { Image(uiImage: picture).resizable().scaledToFill() }
                    .clipped()
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 6) {
                if let place = page.place {
                    Text("Yesterday · \(place)").font(.footnote).foregroundStyle(HarvestSlipPalette.quietInk)
                }
                Text(page.title).font(.system(.title3, design: .serif, weight: .semibold))
                Text(page.playerText).font(.subheadline)
                if let name = page.agentName, !page.agentNote.isEmpty {
                    Text(name).font(.caption.weight(.bold)).foregroundStyle(HarvestSlipPalette.quietInk)
                        .padding(.top, 2)
                    Text(page.agentNote).font(.sampleNote)
                }
                HStack(spacing: 4) {
                    Spacer(minLength: 0)
                    Text("Read the page").font(.subheadline.weight(.semibold))
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).accessibilityHidden(true)
                }
                .foregroundStyle(OrbitPalette.dayHorizon)
                .padding(.top, 2)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { GuidePaperDots() }
        }
        .foregroundStyle(HarvestSlipPalette.ink)
        .background(OrbitPalette.paper)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// A row's words behind the honey stamp of the page it opens. That page's sky card wears the same stamp.
struct SampleStampedLabel: View {
    let title: String
    let detail: String
    let symbol: String
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        HStack(spacing: 12) {
            if !textSize.isAccessibilitySize { GuideStamp(symbol: symbol, size: 38) }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                if !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

/// The Neighbor with a gift they like and the dish to cook, each leading into its own page filled with the sample.
struct SampleGiftAndDish: View {
    @Environment(\.gameNames) private var gameNames
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let leave: ((SampleLeave) -> Void)?

    /// The gift the Neighbor likes best, said as a player would say it.
    private func giftLine(_ visit: NeighborGuide.Visit) -> String {
        guard let gift = visit.gifts.first(where: { $0.reaction == .loved }) ?? visit.gifts.first else { return "" }
        let name = SampleNames.display(gameNames.name(gift.id, fallback: gift.title),
                                       language: GameLanguage(rawValue: gameNames.code) ?? .eng)
        switch gift.reaction {
        case .loved: return String(localized: "Loves \(name)")
        case .liked: return String(localized: "Likes \(name)")
        case .disliked, .conflicting: return "\(name) · \(gift.reaction.reviewTitle)"
        }
    }

    var body: some View {
        if let visit = SamplePlanetStory.neighbor {
            NavigationLink {
                NeighborGiftView(neighbor: visit.neighbor, journal: journal, scope: scope, sample: true, initialVisit: visit)
            } label: {
                let name = gameNames.name(visit.neighbor.id, fallback: visit.neighbor.title)
                SampleStampedLabel(title: SampleNames.display(name, language: GameLanguage(rawValue: gameNames.code) ?? .eng),
                                   detail: giftLine(visit), symbol: GuidePageKind.neighbors.symbol)
            }
            .accessibilityIdentifier("sample-neighbor-gift")
        }
        if let dish = SamplePlanetStory.dish {
            NavigationLink {
                SampleCookingView(journal: journal, scope: scope, leaveSample: leave)
            } label: {
                let language = GameLanguage(rawValue: gameNames.code) ?? .eng
                let title = SampleNames.display(gameNames.recipe(dish), language: language)
                let ingredients = gameNames.ingredients(dish).map { SampleNames.display($0, language: language) }
                SampleStampedLabel(title: title,
                                   detail: ingredients.formatted(.list(type: .and).locale(PlayerLanguage.locale)),
                                   symbol: GuidePageKind.cooking.symbol)
            }
            .accessibilityIdentifier("sample-dish")
        }
    }
}

/// The two ways from the sample to a planet of one's own, as the opening screen offers them.
struct SampleOwnPlanet: View {
    let leave: (SampleLeave) -> Void
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Which little world is yours?").font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text("This planet is made up. Bring in your own from the game, or start with a page in your journal.")
                .font(.subheadline)
            let choices = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
            choices {
                Button { leave(.findPlanet) } label: {
                    OrbitHomeAction(title: String(localized: "Find my planet"), symbol: "link")
                }
                .accessibilityIdentifier("sample-find-my-planet")
                Button { leave(.writePage) } label: {
                    OrbitHomeAction(title: String(localized: "Write a page"))
                }
                .accessibilityIdentifier("sample-write-a-page")
            }
            .buttonStyle(.plain)
        }
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(.white)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.13), in: RoundedRectangle(cornerRadius: 18))
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }
}

/// What follows a made-up dish: the guide that knows every dish of the game, and the guides that need no planet.
struct SampleLeadsOn: View {
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let leave: (SampleLeave) -> Void

    var body: some View {
        Section {
            NavigationLink {
                RecipeGuideView(journal: journal, scope: scope, sample: true)
            } label: { GuideLinkLabel("Look up any dish", symbol: "magnifyingglass") }
            Button { leave(.room(.almanac)) } label: {
                GuideLinkLabel("More guides in the Almanac", symbol: "sparkle")
            }
        } header: {
            GuideHeading("Beyond the sample")
        } footer: {
            Text("This dish is made up. The recipe guide knows the game’s dishes. The Almanac’s guides work without a planet, and opening them leaves the sample.")
        }
    }
}
