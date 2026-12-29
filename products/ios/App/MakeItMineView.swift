import PlanetCore
import SwiftUI

/// Decorating, furniture, outfits and crafting without a chat. Each page asks the planner that answers Sprout.
struct MakeItMineView: View {
    let journal: PlayGoalJournal
    let scope: PlayGoalScope

    var body: some View {
        GuidePage(.making, title: "Make it mine") {
            GuideSection("Home and garden") {
                NavigationLink {
                    DecorateView(journal: journal, scope: scope)
                } label: {
                    entry(String(localized: "Decorate a room or garden"), String(localized: "Sets and pieces for a feel, a colour or a budget."))
                }
                NavigationLink {
                    FurnitureFinderView(journal: journal, scope: scope)
                } label: {
                    entry(String(localized: "How do I get this piece?"), String(localized: "Shop prices, recipes and materials for one piece."))
                }
            }
            GuideSection("Wardrobe") {
                NavigationLink {
                    OutfitPlanView(journal: journal, scope: scope)
                } label: {
                    entry(String(localized: "Plan an outfit"), String(localized: "A look for a style or season, with what is still missing."))
                }
            }
            GuideSection("Workbench") {
                NavigationLink {
                    BagCraftsView(journal: journal, scope: scope)
                } label: {
                    entry(String(localized: "What can my bag craft?"), String(localized: "Furniture designs your counted materials cover."))
                }
            }
        }
    }

    private func entry(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(detail).font(.footnote).foregroundStyle(.secondary)
        }
    }
}

extension String {
    /// Sprout's rows carry exact timestamps. A page shows the same moment as an ordinary date in the player's own time.
    var withPlainDates: String {
        replacing(#/\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z/#) { stamp in
            (try? Date.ISO8601FormatStyle().parse(String(stamp.output)))?.formatted(date: .abbreviated, time: .shortened)
                ?? String(stamp.output)
        }
    }
}

/// One listed price, the way every answer page shows it.
struct ListedPriceRow: View {
    let price: FurniturePrice
    var quantity = 1

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            let amount = price.amount.formatted()
            Text(quantity > 1
                 ? String(localized: "\(price.shop) · \(amount) \(price.unit) each")
                 : String(localized: "\(price.shop) · \(amount) \(price.unit)"))
            if let total = price.total(for: quantity) {
                Text("\(total.formatted()) \(price.unit) for \(quantity)").font(.subheadline)
            }
            if !price.terms.isEmpty {
                Text(price.terms.joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

/// What the decorating form holds. It becomes the planner's question unchanged for the list and for one opened set.
struct DecoratingAsk: Equatable {
    var feel = ""
    var place = ""
    var color = ""
    var material = ""
    var kind = ""
    var size = ""
    var amount: Int?
    var currency = DecoratingGuide.budgetCurrencies[0]
    var rating = false

    func question(language: String) -> DecoratingGuide.Question {
        var question = DecoratingGuide.Question()
        question.language = language
        question.feel = feel
        question.place = place.isEmpty ? nil : place
        _ = question.setTraits(colors: color.isEmpty ? [] : [color], materials: material.isEmpty ? [] : [material])
        question.kinds = kind.isEmpty ? [] : [kind]
        question.maxSize = DecoratingGuide.Size(text: size)
        question.budget = amount.flatMap { DecoratingGuide.Budget(amount: $0, currency: currency) }
        question.homeRating = rating
        return question
    }
}

struct DecorateView: View {
    @Environment(\.gameNames) private var gameNames
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    @State private var draft = DecoratingAsk()
    @State private var amountDraft = ""
    @State private var asked: DecoratingAsk?
    @State private var answer: DecoratingGuide.Answer?
    @State private var busy = false
    @State private var hint: String?
    @State private var failure: String?
    @State private var attempt = 0
    @FocusState private var typing: Bool

    private struct Run: Equatable {
        let asked: DecoratingAsk?
        let language: String
        let attempt: Int
    }

    var body: some View {
        GuidePage(.making, title: "Decorate") {
            Section {
                TextField("Your words, such as cozy cottage", text: $draft.feel)
                    .submitLabel(.search).focused($typing).onSubmit(apply)
                    .accessibilityIdentifier("decorate-feel")
                Menu("Add a feel") {
                    ForEach(DecoratingGuide.feelChoices, id: \.self) { word in
                        Button(word.capitalized) { draft.feel = draft.feel.isEmpty ? word : draft.feel + " " + word }
                    }
                }
                Picker("For", selection: $draft.place) {
                    Text("Either").tag("")
                    Text("Room").tag("room")
                    Text("Garden").tag("garden")
                }
                .pickerStyle(.segmented)
                Picker("Colour", selection: $draft.color) {
                    Text("Any").tag("")
                    ForEach(DecoratingGuide.colorChoices, id: \.self) { Text(spoken($0)).tag($0) }
                }
                Picker("Material", selection: $draft.material) {
                    Text("Any").tag("")
                    ForEach(DecoratingGuide.materialChoices, id: \.self) { Text(spoken($0)).tag($0) }
                }
                TextField("Kind of piece, such as bed or lighting", text: $draft.kind).focused($typing)
                TextField("Largest footprint, such as 2x3", text: $draft.size).focused($typing)
                NumberField(title: String(localized: "Budget"), text: $amountDraft, typing: $typing)
                    .accessibilityIdentifier("decorate-budget")
                Picker("Budget currency", selection: $draft.currency) {
                    ForEach(DecoratingGuide.budgetCurrencies, id: \.self) {
                        Text(GameMoney.name($0, language: gameNames.code)).tag($0)
                    }
                }
                Toggle("Show Home Rating points", isOn: $draft.rating)
                if let hint { Text(hint).foregroundStyle(.secondary) }
                Button("Suggest pieces", action: apply)
                    .accessibilityIdentifier("decorate-apply")
            } header: {
                GuideHeading("How should it feel?")
            } footer: {
                Text("Your words are read on this device. Only the public furniture and shop tables are requested.")
            }
            if let failure {
                Section {
                    Text(failure)
                    Button("Reload") { attempt += 1 }
                }
            }
            if busy { ProgressView("Reading furniture and shops…") }
            if let answer, let asked {
                if let notice = answer.notice { Text(notice.withPlainDates).font(.footnote) }
                if !answer.warnings.isEmpty {
                    Section { ForEach(answer.warnings, id: \.self) { Text($0) } }
                }
                if let question = answer.question { Section { Text(question) } }
                if !answer.sets.isEmpty {
                    Section {
                        ForEach(answer.sets) { set in
                            NavigationLink {
                                DecorLookView(journal: journal, scope: scope, ask: asked, set: set)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(set.name).font(.headline)
                                    Text("\(set.fitting) of \(set.pieces) pieces fit").font(.subheadline)
                                    if !set.reasons.isEmpty {
                                        Text("Why · \(set.reasons.joined(separator: " · "))").font(.subheadline)
                                    }
                                    Text([set.colors, set.materials, set.sources].filter { !$0.isEmpty }.joined(separator: " · "))
                                        .font(.footnote).foregroundStyle(.secondary)
                                    if let missing = set.missing {
                                        Text("Missing \(missing) of \(set.fitting) fitting pieces").font(.subheadline)
                                    }
                                    if let costs = set.costs {
                                        ForEach(costs.lines(copy: .player), id: \.self) { Text($0).font(.footnote) }
                                    }
                                }
                            }
                        }
                    } header: {
                        GuideHeading("Sets that fit")
                    } footer: {
                        Text("Open a set to tick what you already have and see what the rest costs.")
                    }
                }
                if !answer.ideas.isEmpty {
                    GuideSection("Single pieces") {
                        ForEach(answer.ideas) { idea in
                            NavigationLink {
                                FurniturePriceView(journal: journal, scope: scope, id: idea.piece.id, name: idea.piece.name)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    DecorPieceLabel(piece: idea.piece)
                                    Text("Why · \(idea.reasons.joined(separator: " · "))").font(.footnote)
                                }
                            }
                        }
                    }
                }
                if !answer.rating.isEmpty {
                    GuideSection("Home Rating") { ForEach(answer.rating, id: \.self) { Text($0) } }
                }
                DecoratingFooter()
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Done") { typing = false } }
        }
        .task(id: Run(asked: asked, language: gameNames.code, attempt: attempt)) {
            guard let asked else { return }
            failure = nil
            busy = true
            do {
                let result = try await DecoratingGuide.answer(asked.question(language: gameNames.code), using: .shared, copy: .player)
                try Task.checkCancellation()
                answer = result
                busy = false
            } catch {
                // A newer question owns the progress row once this one is cancelled.
                guard !Task.isCancelled else { return }
                failure = PlayerError.message(error, fallback: "Couldn’t load these decorating ideas. Try again when you’re online.")
                busy = false
            }
        }
    }

    private func spoken(_ trait: String) -> String {
        trait.replacingOccurrences(of: "-", with: " ").capitalized
    }

    private func apply() {
        typing = false
        let amount = amountDraft.trimmingCharacters(in: .whitespaces)
        guard amount.isEmpty || (Int(amount).map { (1...1_000_000_000).contains($0) } ?? false) else {
            hint = String(localized: "Use a whole budget of 1 or more.")
            return
        }
        let size = draft.size.trimmingCharacters(in: .whitespaces)
        guard size.isEmpty || DecoratingGuide.Size(text: size) != nil else {
            hint = String(localized: "Give a width and depth such as 2x3.")
            return
        }
        hint = nil
        draft.feel = draft.feel.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.kind = draft.kind.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.size = size
        draft.amount = Int(amount)
        asked = draft
    }
}

/// The catalogue's facts for one piece, kept apart from the reasons a suggestion gives.
struct DecorPieceLabel: View {
    let piece: DecoratingGuide.Piece

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(piece.name).font(.headline)
            let place = piece.place == "either" ? "room or garden" : piece.place
            Text(([piece.set, piece.kind.isEmpty ? nil : piece.kind, place, piece.size] as [String?])
                .compactMap { $0 }.joined(separator: " · ")).font(.subheadline)
            let traits = (piece.colors + piece.materials).map { $0.replacingOccurrences(of: "-", with: " ") }
            if !traits.isEmpty { Text(traits.joined(separator: ", ")).font(.footnote).foregroundStyle(.secondary) }
            let craft = piece.craftingMaterials.map { String(localized: "Craft from \($0)") } ?? (piece.craftable ? String(localized: "Craftable") : nil)
            let sources = [craft].compactMap { $0 } + piece.sources
            if !sources.isEmpty { Text(sources.joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary) }
            ForEach(piece.prices.indices, id: \.self) { ListedPriceRow(price: piece.prices[$0]) }
        }
    }
}

private struct DecoratingFooter: View {
    var body: some View {
        Section {
            Link("Miracle Parade · Shops", destination: ReferenceTable.source("shops"))
        } footer: {
            Text("Suggestions come from names, colours and materials. The catalogue lists no style, and room or garden fit is a guess from kind and slot. Check placement and rotating shelves in game.")
        }
    }
}

/// One set opened as a look. Ticking a piece only changes this comparison and is never saved.
struct DecorLookView: View {
    @Environment(\.gameNames) private var gameNames
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let ask: DecoratingAsk
    let set: DecoratingGuide.SetIdea
    @State private var have: Set<String> = []
    @State private var answer: DecoratingGuide.Answer?
    @State private var failure: String?
    @State private var attempt = 0

    var body: some View {
        GuidePage(.making, title: set.name) {
            if let failure {
                Section {
                    Text(failure)
                    Button("Reload") { attempt += 1 }
                }
            }
            if let answer {
                if let notice = answer.notice { Text(notice.withPlainDates).font(.footnote) }
                if !answer.warnings.isEmpty {
                    Section { ForEach(answer.warnings, id: \.self) { Text($0) } }
                }
                if let question = answer.question { Section { Text(question) } }
                if let look = answer.look {
                    let missing = look.entries.compactMap { entry -> DecoratingGuide.Piece? in
                        if case .piece(let piece, false) = entry { return piece }
                        return nil
                    }
                    Section {
                        Text("Missing \(look.missing) of \(look.fitting) fitting pieces").font(.headline)
                        if !look.reasons.isEmpty { Text("Why · \(look.reasons.joined(separator: " · "))") }
                        if let costs = look.costs { ForEach(costs.lines(copy: .player), id: \.self) { Text($0) } }
                        ForEach(look.craftingMaterials, id: \.self) { Text($0) }
                        if !look.outside.isEmpty {
                            Text("Owned outside this look · \(look.outside.formatted(.list(type: .and).locale(PlayerLanguage.locale)))").font(.footnote)
                        }
                        ForEach(look.questions, id: \.self) { Text($0) }
                    }
                    Section {
                        ForEach(look.entries) { entry in
                            switch entry {
                            case .leftOut(_, let name, let reason):
                                Text("Left out · \(name) · \(reason)").foregroundStyle(.secondary)
                            case .piece(let piece, _):
                                Toggle(isOn: owning(piece.id)) { DecorPieceLabel(piece: piece) }
                            }
                        }
                    } header: {
                        GuideHeading("\(look.setPieces) pieces in this set", figures: true)
                    } footer: {
                        Text("Turn on the pieces you already have. This stays on this page and is not saved.")
                    }
                    if !missing.isEmpty {
                        GuideSection("Get what is missing") {
                            ForEach(missing) { piece in
                                NavigationLink(piece.name) {
                                    FurniturePriceView(journal: journal, scope: scope, id: piece.id, name: piece.name)
                                }
                            }
                        }
                    }
                }
                if !answer.rating.isEmpty {
                    GuideSection("Home Rating") { ForEach(answer.rating, id: \.self) { Text($0) } }
                }
                DecoratingFooter()
            } else if failure == nil {
                ProgressView("Opening the set…")
            }
        }
        .task(id: [have.sorted().joined(separator: ","), gameNames.code, String(attempt)]) {
            failure = nil
            do {
                var question = ask.question(language: gameNames.code)
                question.setName = set.id
                question.have = have.sorted()
                let result = try await DecoratingGuide.answer(question, using: .shared, copy: .player)
                try Task.checkCancellation()
                answer = result
            } catch {
                if !Task.isCancelled { failure = PlayerError.message(error, fallback: "Couldn’t load these decorating ideas. Try again when you’re online.") }
            }
        }
    }

    private func owning(_ id: String) -> Binding<Bool> {
        Binding(get: { have.contains(id) }, set: { owned in
            if owned { have.insert(id) } else { have.remove(id) }
        })
    }
}

/// Pick one piece from the public furniture table. The name is matched on this device as it is typed.
struct FurnitureFinderView: View {
    @Environment(\.gameNames) private var gameNames
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    @State private var names: [RecipeGuide.FurnitureName]?
    @State private var notice: String?
    @State private var query = ""
    @State private var failure: String?
    @State private var attempt = 0

    var body: some View {
        GuidePage(.making, title: "How do I get this piece?") {
            if let failure {
                Section {
                    Text(failure)
                    Button("Reload") { attempt += 1 }
                }
            }
            if let names {
                if let notice { Text(notice).font(.footnote) }
                Section {
                    TextField("Furniture name", text: $query)
                        .accessibilityIdentifier("furniture-name")
                } footer: {
                    Text("Type part of a name in your game language or in English. Nothing you type is sent.")
                }
                let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    let found = names.filter { $0.matches(text) }
                    GuideSection(found.isEmpty ? String(localized: "No matching pieces") : found.count > 25 ? String(localized: "First 25 of \(found.count) pieces", locale: PlayerLanguage.locale) : String(localized: "Matching pieces"),
                                 figures: found.count > 25) {
                        ForEach(found.prefix(25)) { piece in
                            NavigationLink {
                                FurniturePriceView(journal: journal, scope: scope, id: piece.id, name: piece.name)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(piece.name)
                                    let facts = [piece.set, piece.kind.isEmpty ? nil : piece.kind].compactMap { $0 }
                                    if !facts.isEmpty {
                                        Text(facts.joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
            } else if failure == nil {
                ProgressView("Reading the furniture list…")
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .task(id: [gameNames.code, String(attempt)]) {
            failure = nil
            do {
                let result = try await RecipeGuide.shared.furnitureNames(language: gameNames.code)
                try Task.checkCancellation()
                names = result.names
                notice = result.notice?.withPlainDates
            } catch {
                if !Task.isCancelled { failure = PlayerError.message(error, fallback: "Couldn’t load these decorating ideas. Try again when you’re online.") }
            }
        }
    }
}

/// Published ways to get one furniture piece: shops, the Giftarium and recipes with their materials.
struct FurniturePriceView: View {
    @Environment(\.gameNames) private var gameNames
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let id: String
    let name: String
    @State private var quantity = 1
    @State private var plan: FurniturePlan?
    @State private var message: String?
    @State private var failure: String?
    @State private var attempt = 0

    var body: some View {
        GuidePage(.making, title: plan?.name ?? name) {
            Section {
                Stepper("Pieces wanted: \(quantity)", value: $quantity, in: 1...99)
                    .accessibilityIdentifier("furniture-quantity")
            }
            if let failure {
                Section {
                    Text(failure)
                    Button("Reload") { attempt += 1 }
                }
            }
            if let message { Section { Text(message) } }
            if let plan {
                if let notice = plan.notice { Text(notice.withPlainDates).font(.footnote) }
                GuideSection("Where the catalogue points") {
                    if plan.clues.isEmpty { Text("The catalogue lists no acquisition clue for this piece.") }
                    ForEach(plan.clues, id: \.self) { Text($0) }
                }
                GuideSection("Shop prices") {
                    let standing = plan.prices.filter { !$0.temporary }
                    let temporary = plan.prices.filter(\.temporary)
                    ForEach(standing.indices, id: \.self) { ListedPriceRow(price: standing[$0], quantity: plan.quantity) }
                    if plan.noStandingPrice { Text("No standing shop price listed here.") }
                    ForEach(temporary.indices, id: \.self) { ListedPriceRow(price: temporary[$0], quantity: plan.quantity) }
                    if let each = plan.giftariumPrice {
                        VStack(alignment: .leading, spacing: 2) {
                            let price = each.formatted(.number.locale(PlayerLanguage.locale))
                            Text(plan.quantity > 1
                                 ? String(localized: "Giftarium · \(price) Omni-Vouchers each")
                                 : String(localized: "Giftarium · \(price) Omni-Vouchers"))
                            let total = each.multipliedReportingOverflow(by: plan.quantity)
                            if plan.quantity > 1, !total.overflow {
                                Text("\(total.partialValue.formatted()) Omni-Vouchers for \(plan.quantity)").font(.subheadline)
                            }
                        }
                    }
                    if !plan.unreadOffers.isEmpty {
                        Text("Published prices could not be read for \(plan.unreadOffers.joined(separator: " and ")).")
                    }
                }
                GuideSection("Crafting") {
                    if let options = plan.craftingOptions {
                        if options.isEmpty { Text("No published recipe makes this piece. Other sources remain possible.") }
                        ForEach(options) { option in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(option.title).font(.headline)
                                Text(option.yieldNote(quantity: plan.quantity, copy: .player)).font(.subheadline)
                            }
                        }
                    } else {
                        Text("The public recipe list could not be read. Crafting options are unknown.")
                    }
                    if let materials = plan.materials {
                        Text(materials.heading).font(.subheadline.weight(.semibold))
                        if materials.slots.isEmpty { Text("The recipe lists no materials. Check it in game.") }
                        ForEach(materials.slots) { slot in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(slot.amount.map { String(localized: "\($0.formatted()) × \(slot.label)") }
                     ?? String(localized: "Check the quantity of \(slot.label)"))
                                if !slot.choices.isEmpty {
                                    let choices = slot.choices.joined(separator: ", ")
                Text(slot.choices.count == 1 ? choices : String(localized: "One of · \(choices)"))
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                                if slot.partial {
                                    Text("Check eligible items in game.").font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                        }
                        if scope.role != nil {
                            NavigationLink("Compare with my bag") {
                                BagCraftsView(journal: journal, scope: scope, item: plan.id, crafts: materials.crafts)
                            }
                        }
                    } else if plan.materialsUnavailable {
                        Text("The recipe’s materials could not be read. Try again later.")
                    }
                }
                Section {
                    Link("Miracle Parade · Shops", destination: ReferenceTable.source("shops"))
                } footer: {
                    Text(FurniturePlan.closing)
                }
            } else if failure == nil && message == nil {
                ProgressView("Reading shops and recipes…")
            }
        }
        .task(id: [id, String(quantity), gameNames.code, String(attempt)]) {
            failure = nil
            message = nil
            do {
                // The furniture ID picks the piece. Only whole public tables and that piece's own recipe are requested.
                let result = try await RecipeGuide.shared.furniture(id, quantity: quantity, language: gameNames.code)
                try Task.checkCancellation()
                if case .found(let found) = result { plan = found } else {
                    plan = nil
                    message = String(localized: "The furniture list no longer has this piece. Go back and choose it again.")
                }
            } catch {
                if !Task.isCancelled { failure = PlayerError.message(error, fallback: "Couldn’t load these decorating ideas. Try again when you’re online.") }
            }
        }
    }
}
