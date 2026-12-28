import PlanetCore
import SwiftUI
import UIKit

extension HarvestSlipPalette {
    /// Text that supports a row. Still readable on paper at small sizes.
    static let quietInk = ink.opacity(0.74)
    static let ready = Color(red: 0.13, green: 0.42, blue: 0.27)
    static let short = Color(red: 0.66, green: 0.17, blue: 0.14)
    static let check = Color(red: 0.55, green: 0.35, blue: 0)
}

/// One looked-up answer on the journal's paper slip.
///
/// The card shows what the operation returned. It never writes: each action copies or opens a page the app
/// already has, and anything that saves keeps the confirmation on that page.
struct AnswerCardView: View {
    let card: AnswerCard
    let scope: PlayGoalScope
    let readings: [PlanetReading]
    let goals: PlayGoalJournal
    let sample: Bool
    /// A guides-only chat has no journal pages to open.
    var showsActions = true
    @State private var copiedCode: String?
    @ScaledMetric(relativeTo: .caption) private var stepBadge: CGFloat = 22

    /// The actions this journal can carry out. A sample or a journal without a planet has fewer pages to open.
    nonisolated static func offered(_ card: AnswerCard, scope: PlayGoalScope, sample: Bool) -> [AnswerCard.Action] {
        card.actions.filter { action in
            switch action {
            case .copyBuyerCode, .copyBackupCode, .openRecipes, .openGifts, .openPlan: return true
            case .openMarket: return !sample && scope == .personal
            case .countBag, .checkGoalBag: return scope.role != nil
            }
        }
    }

    /// Callable off the main actor: a saved page and a copied card use the same dates as the card.
    nonisolated static func readable(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }

    private func shown(_ line: String) -> String { AnswerCard.reading(line, date: Self.readable) }

    var body: some View {
        // Ages and the end of a price period are read from the clock, so an open chat does not keep them looking fresh.
        TimelineView(.periodic(from: .now, by: 60)) { clock in
            VStack(alignment: .leading, spacing: 14) {
                header
                ForEach(Array(card.sections.enumerated()), id: \.offset) { _, section in
                    sectionView(section)
                }
                if !card.cautions.isEmpty { cautions }
                if !card.evidence.isEmpty || card.expires != nil { standing(at: clock.date) }
                if showsActions { actions }
            }
        }
        .padding(16)
        .frame(maxWidth: 560, alignment: .leading)
        .background(HarvestSlipPalette.paper, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .foregroundStyle(HarvestSlipPalette.ink)
        .tint(HarvestSlipPalette.ink)
        .font(.body)
        // The slip is paper in both appearances, like the harvest receipt.
        .environment(\.colorScheme, .light)
        .contextMenu {
            Button("Copy this card") { UIPasteboard.general.string = card.plainText(date: Self.readable) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("answer-card-" + card.kind.rawValue)
    }

    private var symbol: String {
        switch card.kind {
        case .sale: "tag"
        case .recipe: "fork.knife"
        case .giftRound: "gift"
        case .visitPlan: "list.number"
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(card.eyebrow, systemImage: symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(HarvestSlipPalette.quietInk)
            Text(shown(card.headline))
                .font(.system(.title3, design: .rounded, weight: .bold))
                .fixedSize(horizontal: false, vertical: true)
            if let figure = card.figure {
                Text(figure)
                    .font(.system(.title2, design: .rounded, weight: .bold))
                    .monospacedDigit()
            }
            ForEach(Array(card.summary.enumerated()), id: \.offset) { _, line in
                Text(shown(line)).font(.subheadline).foregroundStyle(HarvestSlipPalette.quietInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func sectionView(_ section: AnswerCard.Section) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Rectangle().fill(HarvestSlipPalette.ink.opacity(0.16)).frame(height: 1)
            if let heading = section.heading {
                Text(heading).font(.caption.weight(.semibold)).foregroundStyle(HarvestSlipPalette.quietInk)
                    .accessibilityAddTraits(.isHeader)
            }
            ForEach(Array(section.rows.enumerated()), id: \.offset) { _, row in
                rowView(row)
            }
        }
    }

    private func rowView(_ row: AnswerCard.Row) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            marker(row)
            VStack(alignment: .leading, spacing: 2) {
                // A long name or large text moves the amount under the name instead of squeezing both.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        rowTitle(row)
                        Spacer(minLength: 0)
                        rowValue(row)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        rowTitle(row).fixedSize(horizontal: false, vertical: true)
                        rowValue(row)
                    }
                }
                ForEach(Array(row.details.enumerated()), id: \.offset) { _, detail in
                    Text(detailLine(detail))
                        .font(.footnote).foregroundStyle(HarvestSlipPalette.quietInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func rowTitle(_ row: AnswerCard.Row) -> some View {
        Text(shown(row.title)).font(.subheadline.weight(.semibold))
    }

    @ViewBuilder private func rowValue(_ row: AnswerCard.Row) -> some View {
        if let value = row.value {
            Text(value).font(.subheadline.weight(.semibold)).monospacedDigit()
        }
    }

    /// Colour never carries a row's standing alone. Each has its own shape and spoken label.
    @ViewBuilder private func marker(_ row: AnswerCard.Row) -> some View {
        if let step = row.step {
            Text("\(step)")
                .font(.caption.weight(.bold)).monospacedDigit()
                .frame(minWidth: stepBadge, minHeight: stepBadge)
                .background(HarvestSlipPalette.honey, in: Circle())
                .accessibilityLabel("Step \(step)")
        } else {
            switch row.mark {
            case .ready:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(HarvestSlipPalette.ready)
                    .accessibilityLabel("Covered")
            case .short:
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(HarvestSlipPalette.short)
                    .accessibilityLabel("Missing")
            case .check:
                Image(systemName: "questionmark.circle.fill").foregroundStyle(HarvestSlipPalette.check)
                    .accessibilityLabel("Check")
            case .plain:
                Image(systemName: "circle.fill").imageScale(.small).scaleEffect(0.4)
                    .foregroundStyle(HarvestSlipPalette.quietInk)
                    .accessibilityHidden(true)
            }
        }
    }

    private func detailLine(_ detail: AnswerCard.Detail) -> String {
        guard let counted = detail.counted else { return shown(detail.text) }
        return shown(detail.text) + " · counted " + counted.formatted(.relative(presentation: .named))
    }

    private var cautions: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(card.cautions.enumerated()), id: \.offset) { _, line in
                Label {
                    Text(shown(line)).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").accessibilityLabel("Caution")
                }
                .font(.footnote)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HarvestSlipPalette.honey.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    /// How old the readings and counts are, and when a price stops being current.
    private func standing(at now: Date) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(card.evidence.enumerated()), id: \.offset) { _, item in
                if let date = item.date {
                    Text("\(item.label) · \(date.formatted(.relative(presentation: .named))) · \(Self.readable(date))")
                } else {
                    Text("\(item.label) · date unknown")
                }
            }
            if let expires = card.expires {
                if now >= expires.date {
                    Text("This was current until \(Self.readable(expires.date)). Check again before acting on it.")
                        .fontWeight(.bold).foregroundStyle(HarvestSlipPalette.ink)
                } else {
                    Text("\(expires.label) \(Self.readable(expires.date))")
                }
            }
        }
        .font(.caption)
        .foregroundStyle(HarvestSlipPalette.quietInk)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var actions: some View {
        let offered = Self.offered(card, scope: scope, sample: sample)
        if !offered.isEmpty {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { actionButtons(offered) }
                VStack(alignment: .leading, spacing: 8) { actionButtons(offered) }
            }
        }
    }

    @ViewBuilder private func actionButtons(_ offered: [AnswerCard.Action]) -> some View {
        ForEach(Array(offered.enumerated()), id: \.offset) { index, action in
            // The first action is the one the answer points at.
            if index == 0 {
                prominent(actionView(action, label: HarvestSlipPalette.paper))
            } else {
                actionView(action, label: HarvestSlipPalette.ink).buttonStyle(.bordered)
            }
        }
    }

    /// The same filled button as the harvest receipt's copy action.
    @ViewBuilder private func prominent(_ button: some View) -> some View {
        if #available(iOS 26, *) {
            button.buttonStyle(.glassProminent)
        } else {
            button.buttonStyle(.borderedProminent)
        }
    }

    /// - Parameter label: The slip sets ink for all its text, so a filled button names its own label colour.
    @ViewBuilder private func actionView(_ action: AnswerCard.Action, label: Color) -> some View {
        switch action {
        case .copyBuyerCode(let code):
            copyButton(code, title: "Copy Star Code", confirmation: "Star Code copied", label: label)
        case .copyBackupCode(let code):
            copyButton(code, title: "Copy backup Star Code", confirmation: "Backup Star Code copied", label: label)
        case .openMarket:
            NavigationLink { HomeShopView() } label: { Text("Open home crop bids").foregroundStyle(label) }
        case .countBag:
            NavigationLink {
                CropBagView(journal: goals, scope: scope, sample: sample)
            } label: { Text("Check this bag").foregroundStyle(label) }
        case .checkGoalBag(let goalID):
            NavigationLink {
                RecipeBagView(goalID: goalID, journal: goals, scope: scope, sample: sample)
            } label: { Text("Check this recipe’s bag").foregroundStyle(label) }
        case .openRecipes:
            NavigationLink {
                RecipeGuideView(journal: goals, scope: scope, sample: sample)
            } label: { Text("Open recipe guide").foregroundStyle(label) }
        case .openGifts:
            NavigationLink {
                NeighborGuideView(journal: goals, scope: scope, sample: sample,
                                  rosterCard: readings.first { $0.roster != nil }, readings: readings)
            } label: { Text("Open Neighbor gift guide").foregroundStyle(label) }
        case .openPlan:
            NavigationLink {
                PlayPlanView(journal: goals, scope: scope, sample: sample, readings: readings, openedFromAnswer: true)
            } label: { Text("Open this play plan").foregroundStyle(label) }
        }
    }

    private func copyButton(_ code: String, title: String, confirmation: String, label: Color) -> some View {
        Button {
            UIPasteboard.general.string = code
            copiedCode = code
        } label: {
            Text(copiedCode == code ? confirmation : title).foregroundStyle(label)
        }
        .accessibilityValue(code)
    }
}

/// The cards of one answer, in the order the operations returned them.
struct AnswerCards: View {
    let cards: [AnswerCard]
    let scope: PlayGoalScope
    let readings: [PlanetReading]
    let goals: PlayGoalJournal
    let sample: Bool
    var showsActions = true

    /// Destinations the cards already offer, so the plain links below them need not repeat them.
    nonisolated static func offered(_ cards: [AnswerCard], scope: PlayGoalScope, sample: Bool) -> [AnswerCard.Action] {
        cards.flatMap { AnswerCardView.offered($0, scope: scope, sample: sample) }
    }

    var body: some View {
        ForEach(Array(cards.enumerated()), id: \.offset) { _, card in
            AnswerCardView(card: card, scope: scope, readings: readings, goals: goals, sample: sample,
                           showsActions: showsActions)
        }
    }
}
