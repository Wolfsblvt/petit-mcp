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
    @ScaledMetric(relativeTo: .caption) private var barHeight: CGFloat = 10
    /// The narrowest a destination can be beside another: room for an amount such as "130 Dough" on one line.
    /// It grows with the text, so large text and the narrowest screens put one destination above the other.
    @ScaledMetric(relativeTo: .footnote) private var narrowestOption: CGFloat = 140
    private let rowSpacing: CGFloat = 8

    /// The actions this journal can carry out. A sample or a journal without a planet has fewer pages to open.
    nonisolated static func offered(_ card: AnswerCard, scope: PlayGoalScope, sample: Bool) -> [AnswerCard.Action] {
        card.actions.filter { action in
            switch action {
            case .copyBuyerCode, .copyBackupCode, .openRecipes, .openGifts, .openPlan,
                 .openCatchGuide, .openShopGuide, .openDoughGuide, .openDailyGuide: return true
            case .openMarket: return !sample && scope == .personal
            case .countBag, .checkGoalBag: return scope.role != nil
            }
        }
    }

    /// Callable off the main actor: a saved page and a copied card use the same dates as the card.
    nonisolated static func readable(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(PlayerLanguage.locale))
    }

    /// An operation's line with its exact timestamps worded for the player.
    nonisolated static func playerLine(_ line: String) -> String { AnswerCard.reading(line, date: readable) }

    private func shown(_ line: String) -> String { Self.playerLine(line) }

    var body: some View {
        // Ages and the end of a price period are read from the clock, so an open chat does not keep them looking fresh.
        TimelineView(.periodic(from: .now, by: 60)) { clock in
            VStack(alignment: .leading, spacing: 14) {
                header(at: clock.date)
                if case .choice(let choice) = card.picture {
                    choiceView(choice, ended: card.kind == .sale && (card.expires.map { clock.date >= $0.date } ?? false))
                }
                ForEach(Array(card.sections.enumerated()), id: \.offset) { _, section in
                    sectionView(section, at: clock.date)
                }
                if !card.cautions.isEmpty { cautions }
                if !card.evidence.isEmpty || (card.kind == .sale && card.expires != nil) { standing(at: clock.date) }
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
            let text = card.plainText(date: Self.readable, language: .player)
            Button("Copy this card") { UIPasteboard.general.string = text }
            ShareLink(item: text)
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
        case .catchNow: "fish"
        case .shopping: "bag"
        case .dough: "tag"
        case .beforeReset: "hourglass"
        }
    }

    private var drawsChoice: Bool {
        if case .choice = card.picture { return true }
        return false
    }

    private func header(at now: Date) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(card.eyebrow, systemImage: symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(HarvestSlipPalette.quietInk)
            Text(shown(card.headline))
                .font(.system(.title3, design: .rounded, weight: .bold))
                .fixedSize(horizontal: false, vertical: true)
            // Two destinations each carry their own amount, so one total above them would only repeat the chosen one.
            if let figure = card.figure, !drawsChoice {
                Text(figure)
                    .font(.system(.title2, design: .rounded, weight: .bold))
                    .monospacedDigit()
            }
            if case .minutes(let minutes) = card.picture { minutesView(minutes) }
            if card.kind != .sale, let expires = card.expires {
                let time = Self.readable(expires.date)
                if now >= expires.date {
                    if card.kind == .dough {
                        Text("Quoted crop bids expired at \(time). Check prices before selling.").font(.subheadline.bold())
                    } else {
                        Text("That game day ended at \(time). Check the new day in game.").font(.subheadline.bold())
                    }
                } else {
                    Text("\(expires.label) · \(time)").font(.subheadline.weight(.semibold))
                }
            }
            ForEach(Array(card.summary.enumerated()), id: \.offset) { _, line in
                Text(shown(line)).font(.subheadline).foregroundStyle(HarvestSlipPalette.quietInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    /// The visit's minutes as a bar: one piece for each timed step, in order, and the rest of the visit left open.
    ///
    /// A step without a time has no piece. The line under the bar says how many there are, with the same dashed
    /// ring those steps wear on the rail.
    @ViewBuilder private func minutesView(_ minutes: AnswerCard.Minutes) -> some View {
        let timed = minutes.steps.compactMap { $0 }
        if let available = minutes.available, max(available, minutes.planned) > 0 {
            let whole = CGFloat(max(available, minutes.planned))
            GeometryReader { space in
                HStack(spacing: 2) {
                    ForEach(Array(timed.enumerated()), id: \.offset) { index, length in
                        // Neighbouring steps differ in weight and are parted by paper, so the order reads without colour.
                        Rectangle().fill(HarvestSlipPalette.ink.opacity(index.isMultiple(of: 2) ? 1 : 0.62))
                            .frame(width: max(2, (space.size.width - 2 * CGFloat(timed.count)) * CGFloat(length) / whole))
                    }
                    Spacer(minLength: 0)
                }
            }
            .frame(height: barHeight)
            .background(HarvestSlipPalette.ink.opacity(0.14))
            .clipShape(Capsule())
            .padding(.top, 4)
            // The figure above and the line below say the same in words.
            .accessibilityHidden(true)
        }
        let balance = minutes.balance(language: .player)
        if balance != nil || minutes.untimedNote != nil {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let balance { Text(balance) }
                    if balance != nil, minutes.untimedNote != nil { Text("·").accessibilityHidden(true) }
                    untimedLegend(minutes)
                }
                VStack(alignment: .leading, spacing: 2) {
                    if let balance { Text(balance) }
                    untimedLegend(minutes).fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.subheadline).foregroundStyle(HarvestSlipPalette.quietInk)
        }
    }

    @ViewBuilder private func untimedLegend(_ minutes: AnswerCard.Minutes) -> some View {
        if let note = minutes.untimedNote(language: .player) {
            Label {
                Text(note)
            } icon: {
                Circle().strokeBorder(HarvestSlipPalette.ink.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, dash: [3, 2.5]))
                    .frame(width: stepBadge * 0.6, height: stepBadge * 0.6)
                    .accessibilityHidden(true)
            }
        }
    }

    /// Whether a numbered step has minutes in the bar. Only a plan's picture can say it has none.
    private func isTimed(_ row: AnswerCard.Row) -> Bool {
        guard case .minutes(let minutes) = card.picture, let step = row.step,
              minutes.steps.indices.contains(step - 1) else { return true }
        return minutes.steps[step - 1] != nil
    }

    /// Where the answer can be carried out, side by side so the difference is the first thing read.
    ///
    /// The chosen destination carries the honey and says why it was chosen. Large text and a narrow cover put one
    /// above the other. Once the prices have ended, nothing is marked as the better choice any more.
    private func choiceView(_ choice: AnswerCard.Choice, ended: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if ended {
                Label("These prices have ended", systemImage: "hourglass")
                    .font(.footnote.weight(.bold))
                    .accessibilityAddTraits(.isHeader)
            }
            if card.kind == .dough {
                // Keep reading order across pairs. The existing fit check stacks each pair at large text sizes.
                ForEach(Array(stride(from: 0, to: choice.options.count, by: 2)), id: \.self) { first in
                    optionPair(Array(choice.options.dropFirst(first).prefix(2)), ended: ended)
                }
            } else {
                optionPair(choice.options, ended: ended)
            }
            ForEach(Array(choice.doubts.enumerated()), id: \.offset) { _, doubt in
                Label {
                    Text(shown(doubt)).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "questionmark.circle.fill").foregroundStyle(HarvestSlipPalette.check)
                        .accessibilityLabel("Check")
                }
                .font(.footnote)
                .accessibilityElement(children: .combine)
            }
        }
    }

    @ViewBuilder private func optionPair(_ options: [AnswerCard.Choice.Option], ended: Bool) -> some View {
        if options.count > 1 {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                        optionView(option, ended: ended)
                            .frame(minWidth: narrowestOption, idealWidth: narrowestOption, maxWidth: .infinity,
                                   maxHeight: .infinity, alignment: .topLeading)
                            .background { optionBackground(option, ended: ended) }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                optionStack(options, ended: ended)
            }
        } else {
            optionStack(options, ended: ended)
        }
    }

    private func optionStack(_ options: [AnswerCard.Choice.Option], ended: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                optionView(option, ended: ended)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .background { optionBackground(option, ended: ended) }
            }
        }
    }

    private func optionView(_ option: AnswerCard.Choice.Option, ended: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            // The reason is words with a seal, so the choice does not rest on the honey alone.
            if let badge = option.badge, !ended {
                Label(badge, systemImage: "checkmark.seal.fill").font(.caption.weight(.bold))
            }
            Text(shown(option.title)).font(.caption.weight(.semibold)).foregroundStyle(HarvestSlipPalette.quietInk)
            if let amount = option.amount {
                Text(amount).font(.system(.title2, design: .rounded, weight: .bold)).monospacedDigit()
            }
            ForEach(Array(option.notes.enumerated()), id: \.offset) { _, note in
                Text(shown(note)).font(.footnote).foregroundStyle(HarvestSlipPalette.quietInk)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 10).padding(.horizontal, 12)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func optionBackground(_ option: AnswerCard.Choice.Option, ended: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        if ended {
            shape.strokeBorder(HarvestSlipPalette.ink.opacity(0.45), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
        } else if option.badge != nil {
            shape.fill(HarvestSlipPalette.honey)
        } else {
            shape.fill(HarvestSlipPalette.ink.opacity(0.07))
        }
    }

    private func sectionView(_ section: AnswerCard.Section, at now: Date) -> some View {
        VStack(alignment: .leading, spacing: rowSpacing) {
            Rectangle().fill(HarvestSlipPalette.ink.opacity(0.16)).frame(height: 1)
            if let heading = section.heading {
                Text(heading).font(.caption.weight(.semibold)).foregroundStyle(HarvestSlipPalette.quietInk)
                    .accessibilityAddTraits(.isHeader)
            }
            ForEach(Array(section.rows.enumerated()), id: \.offset) { index, row in
                // Numbered steps hang on one rail, from each number to the next.
                let next = section.rows.indices.contains(index + 1) ? section.rows[index + 1] : nil
                rowView(row, at: now, leadsToNextStep: row.step != nil && next?.step != nil)
            }
        }
    }

    private func rowView(_ row: AnswerCard.Row, at now: Date, leadsToNextStep: Bool) -> some View {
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
                if let deadline = row.deadline {
                    Text(AnswerCard.deadlineLine(deadline, at: now, date: Self.readable))
                        .font(.footnote.weight(now >= deadline ? .bold : .regular))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Drawn behind the row, from the middle of this number to the middle of the next, so the numbers cover its ends.
        .background(alignment: .topLeading) {
            if leadsToNextStep {
                Rectangle().fill(HarvestSlipPalette.ink.opacity(0.25))
                    .frame(width: 1.5)
                    .padding(.top, stepBadge / 2)
                    .padding(.bottom, -(rowSpacing + stepBadge / 2))
                    .frame(width: stepBadge)
                    .accessibilityHidden(true)
            }
        }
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
            let timed = isTimed(row)
            Text("\(step)")
                .font(.caption.weight(.bold)).monospacedDigit()
                .frame(minWidth: stepBadge, minHeight: stepBadge)
                // A step without a time wears a dashed ring on paper instead of the honey. Paper hides the rail behind it.
                .background(timed ? HarvestSlipPalette.honey : HarvestSlipPalette.paper, in: Circle())
                .overlay {
                    if !timed {
                        Circle().strokeBorder(HarvestSlipPalette.ink.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, dash: [3, 2.5]))
                    }
                }
                .accessibilityLabel(timed ? String(localized: "Step \(step)", locale: PlayerLanguage.locale) : String(localized: "Step \(step), no time estimate", locale: PlayerLanguage.locale))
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
        let age = counted.formatted(.relative(presentation: .named).locale(PlayerLanguage.locale))
        return String(localized: "\(shown(detail.text)) · counted \(age)")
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
                    Text("\(item.label) · \(date.formatted(.relative(presentation: .named).locale(PlayerLanguage.locale))) · \(Self.readable(date))")
                } else {
                    Text("\(item.label) · date unknown")
                }
            }
            if card.kind == .sale, let expires = card.expires {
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
            copyButton(code, title: String(localized: "Copy Star Code"), confirmation: String(localized: "Star Code copied"), label: label)
        case .copyBackupCode(let code):
            copyButton(code, title: String(localized: "Copy backup Star Code"), confirmation: String(localized: "Backup Star Code copied"), label: label)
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
                RecipeGuideView(journal: goals, scope: scope, sample: sample, openingOn: sample ? nil : card.recipeName)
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
        case .openCatchGuide:
            NavigationLink {
                CatchGuideView(journal: goals, scope: scope, sample: sample)
            } label: { Text("Open catch guide").foregroundStyle(label) }
        case .openShopGuide:
            NavigationLink {
                ShopGuideView(journal: goals, scope: scope)
            } label: { Text("Open shop guide").foregroundStyle(label) }
        case .openDoughGuide:
            NavigationLink {
                TonightView(context: .init(journal: goals, scope: scope, sample: sample, readings: readings), topic: .dough)
            } label: { Text("Open Dough guide").foregroundStyle(label) }
        case .openDailyGuide:
            NavigationLink {
                BeforeResetView(journal: goals, scope: scope, sample: sample)
            } label: { Text("Open reset planner").foregroundStyle(label) }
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
