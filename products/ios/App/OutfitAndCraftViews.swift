import PlanetCore
import SwiftUI

/// Plan a player outfit without a chat. A saved wardrobe is compared on this device and never sent.
struct OutfitPlanView: View {
    @Environment(\.gameNames) private var gameNames
    let journal: PlayGoalJournal
    let scope: PlayGoalScope

    private struct Asked: Equatable {
        var feel = ""
        var wearing = ""
        var saved = false
        var amount: Int?
        var currency = ""
        /// Pieces ticked as owned on this page, by clothing ID.
        var have: [String] = []
    }

    private struct Run: Equatable {
        let asked: Asked?
        let language: String
        let attempt: Int
    }

    @State private var draft = Asked()
    @State private var amountDraft = ""
    @State private var asked: Asked?
    @State private var answer: OutfitGuide.Answer?
    @State private var busy = false
    @State private var hint: String?
    @State private var failure: String?
    @State private var attempt = 0
    @FocusState private var typing: Bool

    var body: some View {
        GuidePage(.making, title: "Plan an outfit") {
            Section {
                TextField("Style, colour or season", text: $draft.feel)
                    .submitLabel(.search).focused($typing).onSubmit(apply)
                    .accessibilityIdentifier("outfit-feel")
                TextField("A piece to start from (optional)", text: $draft.wearing).focused($typing)
                if scope.role != nil {
                    Toggle("Use this planet’s saved wardrobe", isOn: $draft.saved)
                }
                NumberField(title: String(localized: "Budget"), text: $amountDraft, typing: $typing)
                    .accessibilityIdentifier("outfit-budget")
                if !amountDraft.isEmpty {
                    TextField("Budget currency", text: $draft.currency).focused($typing)
                }
                if let hint { Text(hint).foregroundStyle(.secondary) }
                Button("Plan an outfit", action: apply)
                    .accessibilityIdentifier("outfit-apply")
            } header: {
                GuideHeading("What should it look like?")
            } footer: {
                Text("Try sporty, blue, wool or winter. Your words and wardrobe are read on this device. Only the public clothing and shop tables are requested.")
            }
            if let failure {
                Section {
                    Text(failure)
                    Button("Reload") { attempt += 1 }
                }
            }
            if busy { ProgressView("Reading clothing and shops…") }
            if let answer {
                if let notice = answer.notice { Text(notice.withPlainDates).font(.footnote) }
                if !answer.notes.isEmpty {
                    Section { ForEach(answer.notes, id: \.self) { Text($0) } }
                }
                if let question = answer.question { Section { Text(question) } }
                ForEach(answer.looks) { look in
                    Section {
                        ForEach(look.pieces) { piece in
                            if piece.owned && !(asked?.have.contains(piece.id) ?? false) {
                                pieceLabel(piece)
                            } else {
                                Toggle(isOn: owning(piece.id)) { pieceLabel(piece) }
                            }
                        }
                        ForEach(look.summary(copy: .player), id: \.self) { Text($0) }
                    } header: {
                        GuideHeading(look.published ? String(localized: "\(look.name) · published set") : look.name)
                    }
                }
                Section {
                    Link("Miracle Parade · Shops", destination: ReferenceTable.source("shops"))
                } footer: {
                    if answer.looks.isEmpty {
                        Text("Missing means zero or unconfirmed ownership. Check stock and unlocks in game. Only standing player prices count.")
                    } else {
                        Text("Turn on a piece you already have to take it off the cost. Missing means zero or unconfirmed ownership. Check stock and unlocks in game. Only standing player prices count.")
                    }
                }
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
                var question = OutfitGuide.Question()
                question.language = gameNames.code
                question.feel = asked.feel
                question.wearing = asked.wearing.isEmpty ? [] : [asked.wearing]
                question.have = asked.have
                if let amount = asked.amount { question.budget = (amount, asked.currency) }
                // The wardrobe joins the answer on this device. Only whole public tables are requested.
                let plan = asked.saved && scope.role != nil ? try await journal.read(scope) : nil
                let result = try await OutfitGuide.answer(question, using: .shared, plan: plan, copy: .player)
                try Task.checkCancellation()
                answer = result
                busy = false
            } catch {
                // A newer question owns the progress row once this one is cancelled.
                guard !Task.isCancelled else { return }
                failure = PlayerError.message(error, fallback: "Couldn’t load this guide. Try again when you’re online.")
                busy = false
            }
        }
    }

    private func pieceLabel(_ piece: OutfitGuide.PieceRow) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(piece.name).font(.headline)
            let slot = piece.slot.replacingOccurrences(of: "-", with: " ").capitalized
            Text(piece.owned ? String(localized: "\(slot) · owned") : String(localized: "\(slot) · missing"))
                .font(.subheadline)
            if !piece.evidence.isEmpty { Text(piece.evidence.withPlainDates).font(.footnote).foregroundStyle(.secondary) }
            if let pairing = piece.pairing { Text("Why · \(pairing)").font(.subheadline) }
            if !piece.traits.isEmpty {
                Text(piece.traits.joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary)
            }
            if !piece.sources.isEmpty {
                Text(piece.sources.joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary)
            }
            if !piece.owned {
                ForEach(piece.prices.indices, id: \.self) { ListedPriceRow(price: piece.prices[$0]) }
            }
        }
    }

    private func owning(_ id: String) -> Binding<Bool> {
        Binding(get: { asked?.have.contains(id) ?? false }, set: { owned in
            guard var next = asked else { return }
            next.have.removeAll { $0 == id }
            if owned { next.have = (next.have + [id]).sorted() }
            draft.have = next.have
            asked = next
        })
    }

    private func apply() {
        typing = false
        let amount = amountDraft.trimmingCharacters(in: .whitespaces)
        guard amount.isEmpty || (Int(amount).map { (0...1_000_000_000).contains($0) } ?? false) else {
            hint = String(localized: "Use a whole budget of zero or more.")
            return
        }
        draft.feel = draft.feel.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.wearing = draft.wearing.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.currency = draft.currency.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.amount = Int(amount)
        if draft.amount != nil && draft.currency.isEmpty { draft.currency = GameMoney.name("Dough", language: gameNames.code) }
        guard !draft.feel.isEmpty || !draft.wearing.isEmpty || draft.amount != nil || draft.saved else {
            hint = String(localized: "Give a style, a colour, a starting piece or a budget.")
            return
        }
        hint = nil
        asked = draft
    }
}

/// Furniture designs compared with one bag. Every design is checked on its own and nothing is spent or saved.
struct BagCraftsView: View {
    @Environment(\.gameNames) private var gameNames
    let journal: PlayGoalJournal
    let scope: PlayGoalScope

    private struct Count: Identifiable, Equatable {
        let id = UUID()
        var name = ""
        var quantity = ""
    }

    private struct Said: Equatable {
        let name: String
        let quantity: Int?
    }

    private struct Asked: Equatable {
        var item = ""
        var place = ""
        var crafts = 1
        var saved = false
        var said: [Said] = []
    }

    private struct Run: Equatable {
        let asked: Asked?
        let language: String
        let attempt: Int
    }

    @State private var draft: Asked
    @State private var counts: [Count] = []
    @State private var asked: Asked?
    @State private var head: CraftGuide.Answer?
    @State private var covered: [CraftGuide.DesignRow] = []
    @State private var toCheck: [CraftGuide.DesignRow] = []
    @State private var nextOffset: Int?
    @State private var loadingMore = false
    @State private var busy = false
    @State private var hint: String?
    @State private var failure: String?
    @State private var attempt = 0
    @FocusState private var typing: Bool

    private var run: Run { Run(asked: asked, language: gameNames.code, attempt: attempt) }

    init(journal: PlayGoalJournal, scope: PlayGoalScope, item: String? = nil, crafts: Int = 1) {
        self.journal = journal
        self.scope = scope
        let first = Asked(item: item ?? "", crafts: crafts, saved: scope.role != nil)
        _draft = State(initialValue: first)
        // An open planet or a chosen piece already says enough to compare.
        _asked = State(initialValue: scope.role != nil || item != nil ? first : nil)
    }

    var body: some View {
        GuidePage(.making, title: "What can my bag craft?") {
            Section {
                if scope.role != nil {
                    Toggle("Use this planet’s saved counts", isOn: $draft.saved)
                }
                ForEach($counts) { $count in
                    HStack {
                        TextField("Material", text: $count.name).focused($typing)
                        TextField("Count", text: $count.quantity)
                            .keyboardType(.numberPad).multilineTextAlignment(.trailing).frame(maxWidth: 96)
                            .accessibilityLabel(count.name.isEmpty ? String(localized: "Count") : String(localized: "Count of \(count.name)", locale: PlayerLanguage.locale)).focused($typing)
                    }
                }
                .onDelete { counts.remove(atOffsets: $0) }
                Button("Add a material") { counts.append(Count()) }
                    .accessibilityIdentifier("craft-add-material")
            } header: {
                GuideHeading("Your materials")
            } footer: {
                Text("Leave a count empty when you have some but did not count. Counts typed here are for this check only.")
            }
            Section {
                TextField("Piece or kind (optional)", text: $draft.item).focused($typing)
                    .accessibilityIdentifier("craft-item")
                Picker("For", selection: $draft.place) {
                    Text("Either").tag("")
                    Text("Room").tag("room")
                    Text("Garden").tag("garden")
                }
                .pickerStyle(.segmented)
                Stepper("Crafts of each design: \(draft.crafts)", value: $draft.crafts, in: 1...99)
                if let hint { Text(hint).foregroundStyle(.secondary) }
                Button("Check my bag", action: apply)
                    .accessibilityIdentifier("craft-apply")
            } header: {
                GuideHeading("What to make")
            } footer: {
                Text("Materials are compared on this device. Only the public recipe, furniture and material tables are requested.")
            }
            if let failure {
                Section {
                    Text(failure)
                    Button("Reload") { attempt += 1 }
                }
            }
            if busy { ProgressView("Reading designs and materials…") }
            if let head {
                if let notice = head.notice { Text(notice.withPlainDates).font(.footnote) }
                if !head.confirm.isEmpty {
                    Section { ForEach(head.confirm, id: \.self) { Text($0) } }
                }
                if let question = head.question { Section { Text(question) } }
                else {
                    if head.coveredCount == 0 && head.toCheckCount == 0 {
                        Section { Text("No matching designs. Try a name, or count a material first.") }
                    }
                    if !covered.isEmpty {
                        GuideSection("Covered · \(head.coveredCount)", figures: true) { ForEach(covered) { design($0) } }
                    }
                    if !toCheck.isEmpty {
                        GuideSection("To check · \(head.toCheckCount)", figures: true) { ForEach(toCheck) { design($0) } }
                    }
                    if nextOffset != nil {
                        Button(loadingMore ? String(localized: "Reading more…") : String(localized: "Show more designs"), action: more)
                            .disabled(loadingMore)
                            .accessibilityIdentifier("craft-more")
                    }
                }
                Section {
                    Link("Community data from Miracle Parade", destination: URL(string: "https://miracleparade.com")!)
                } footer: {
                    Text("Each design uses the same bag on its own. Nothing is saved or spent. Check your Inspo Cards in game. Room and garden are suggestions.")
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Done") { typing = false } }
        }
        .task(id: run) {
            guard let asked else { return }
            failure = nil
            busy = true
            do {
                let answer = try await read(asked, offset: 0)
                try Task.checkCancellation()
                head = answer
                covered = answer.covered
                toCheck = answer.toCheck
                nextOffset = answer.nextOffset
                busy = false
            } catch {
                // A newer question owns the progress row once this one is cancelled.
                guard !Task.isCancelled else { return }
                failure = PlayerError.message(error, fallback: "Couldn’t load this guide. Try again when you’re online.")
                busy = false
            }
        }
    }

    private func design(_ row: CraftGuide.DesignRow) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(row.name).font(.headline)
            let place = row.displayPlace(copy: .player)
            Text(place + (row.outputPerCraft.map { String(localized: " · \($0) per craft", locale: PlayerLanguage.locale) } ?? "")).font(.subheadline)
            Text("Inspo Card · \((row.unlocks.isEmpty ? String(localized: "unlock unknown") : row.unlocks.joined(separator: " · ")))")
                .font(.footnote).foregroundStyle(.secondary)
            if row.complete {
                ForEach(row.materials) { material in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(needs(material))
                        if !material.evidence.isEmpty {
                            Text(material.evidence.withPlainDates).font(.footnote).foregroundStyle(.secondary)
                        }
                        if let places = material.whereToFind {
                            Text("Where · \((places.isEmpty ? String(localized: "unknown") : places.joined(separator: ", ")))")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                Text(row.maximum.map { String(localized: "These counts cover \($0.formatted()) crafts", locale: PlayerLanguage.locale) } ?? String(localized: "Crafts stay open until every count is known"))
                    .font(.subheadline)
            } else {
                Text("Incomplete recipe · check the card in game.")
            }
        }
    }

    private func needs(_ material: CraftGuide.MaterialRow) -> String {
        var line = String(localized: "\(material.name) · need \(material.need.formatted())", locale: PlayerLanguage.locale)
        if let have = material.have, let missing = material.missing {
            line += String(localized: " · have \(have.formatted())", locale: PlayerLanguage.locale) + (missing > 0 ? String(localized: " · missing \(missing.formatted())", locale: PlayerLanguage.locale) : "")
        } else {
            line += String(localized: " · count open")
            if let amount = material.ifConfirmed, let crafts = material.ifConfirmedCrafts {
                line += String(localized: " · \(amount.formatted()) would cover \(crafts.formatted()) crafts if it is this material", locale: PlayerLanguage.locale)
            }
        }
        return line
    }

    private func read(_ asked: Asked, offset: Int) async throws -> CraftGuide.Answer {
        var question = CraftGuide.Question()
        question.language = gameNames.code
        question.item = asked.item.isEmpty ? nil : asked.item
        question.place = asked.place.isEmpty ? nil : asked.place
        question.crafts = asked.crafts
        question.limit = 8
        question.offset = offset
        question.said = asked.said.map { ($0.name, $0.quantity) }
        // Counts are compared on this device. Only whole public tables are requested.
        let plan = asked.saved && scope.role != nil ? try await journal.read(scope) : nil
        return try await CraftGuide.answer(question, using: .shared, plan: plan, copy: .player)
    }

    private func apply() {
        typing = false
        var said: [Said] = []
        for count in counts {
            let name = count.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let quantity = count.quantity.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { continue }
            guard quantity.isEmpty || (Int(quantity).map { (0...1_000_000_000).contains($0) } ?? false) else {
                hint = String(localized: "Use a whole count of zero or more for \(name), or leave it empty.", locale: PlayerLanguage.locale)
                return
            }
            said.append(Said(name: name, quantity: Int(quantity)))
        }
        draft.item = draft.item.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.said = said
        guard draft.saved || !said.isEmpty || !draft.item.isEmpty else {
            hint = String(localized: "Add a material you have, or name a piece.")
            return
        }
        hint = nil
        asked = draft
    }

    private func more() {
        guard let offset = nextOffset, let asking = asked, !loadingMore else { return }
        let running = run
        loadingMore = true
        Task { @MainActor in
            defer { loadingMore = false }
            do {
                let answer = try await read(asking, offset: offset)
                guard running == run else { return }
                covered += answer.covered
                toCheck += answer.toCheck
                nextOffset = answer.nextOffset
            } catch {
                failure = PlayerError.message(error, fallback: "Couldn’t load this guide. Try again when you’re online.")
            }
        }
    }
}
