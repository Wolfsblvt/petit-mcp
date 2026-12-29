import PlanetCore
import PlanetTools
import Security
import SwiftUI
import UIKit

enum APIProvider: String, CaseIterable {
    case openAI = "OpenAI"
    case claude = "Claude"

    func route(modelLimit: Int? = nil) -> ModelTurn.Provider {
        switch self {
        case .openAI: return .responses
        case .claude: return .claude(maxTokens: min(4096, modelLimit ?? 4096))
        }
    }
}

private enum ChatGPTPlanPreview {
    // Keep the option off in distributed builds. The debug flag is for local qualification.
#if DEBUG && CHATGPT_PLAN_PREVIEW
    static let available = true
#else
    static let available = false
#endif
}

private enum ConversationAccess {
    case key(String)
    case chatGPTPlan(account: String)

    var usesPlan: Bool {
        if case .chatGPTPlan = self { return true }
        return false
    }
}

/// Keys are separate from the journal, exports and chat transcript.
private actor ModelKeys {
    static let shared = ModelKeys()
    enum Failure: Error { case unavailable }

    private func query(_ provider: APIProvider) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.wolfsblvt.petitplanet.journal.model",
         kSecAttrAccount as String: provider.rawValue]
    }

    func read(_ provider: APIProvider) throws -> String? {
        var search = query(provider)
        search[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data, let key = String(data: data, encoding: .utf8) else {
            throw Failure.unavailable
        }
        return key
    }

    func save(_ key: String, for provider: APIProvider) throws {
        var item = query(provider)
        item[kSecValueData as String] = Data(key.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw Failure.unavailable }
    }

    func remove(_ provider: APIProvider) throws {
        let status = SecItemDelete(query(provider) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.unavailable }
    }
}

struct APIChatSetup: View {
    let scope: PlayGoalScope
    let cards: [PlanetReading]
    let goals: PlayGoalJournal
    let sample: Bool
    @State private var provider: APIProvider

    init(scope: PlayGoalScope, cards: [PlanetReading], goals: PlayGoalJournal, sample: Bool,
         startingWith provider: APIProvider = .openAI) {
        self.scope = scope
        self.cards = cards
        self.goals = goals
        self.sample = sample
        _provider = State(initialValue: provider)
    }

    var body: some View {
        VStack(spacing: 0) {
#if targetEnvironment(simulator)
            if sample && ProcessInfo.processInfo.arguments.contains("-ReviewAPIContinuation") {
                NavigationLink("Try sample conversation") {
                    APIConversation(provider: .openAI, modelID: "sample", modelLimit: nil, access: .key(""), includeJournal: false,
                                    scope: scope, cards: cards, goals: goals, sample: true)
                }
            }
#endif
            Picker("Provider", selection: $provider) {
                ForEach(APIProvider.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).padding(.horizontal)
            ProviderSetup(provider: provider, scope: scope, cards: cards, goals: goals, sample: sample)
                .id(provider)
        }
    }
}

private struct ProviderSetup: View {
    let provider: APIProvider
    let scope: PlayGoalScope
    let cards: [PlanetReading]
    let goals: PlayGoalJournal
    let sample: Bool
    @State private var includeJournal = false
    @State private var chatting = false
    @State private var key = ""
    @State private var saved = false
    @State private var remember = false
    @State private var ready = false
    @State private var models: [ProviderModel] = []
    @State private var modelID = ""
    @State private var lookup: Task<Void, Never>?
    @State private var notice: String?
    @AppStorage("preferChatGPTPlan") private var preferPlan = false
    @State private var planSettings: ChatGPTPlanSession.Settings?
    @State private var planWindow: UIWindow?
    @State private var signingIn = false
    @State private var showPlanWelcome = false
    @AppStorage("hasSeenChatGPTPlanWelcome") private var hasSeenPlanWelcome = false
    @Environment(\.scenePhase) private var scenePhase

    private var offersPlan: Bool { ChatGPTPlanPreview.available && provider == .openAI && !sample }
    private var usePlan: Bool { offersPlan && preferPlan }
    private var plan: ChatGPTPlanSession { .device }
    private var conversationAccess: ConversationAccess? {
        if usePlan {
            guard let active = planSettings?.active, active.sharingEnabled else { return nil }
            return .chatGPTPlan(account: active.id)
        }
        return .key(key)
    }

    var body: some View {
        Form {
            Section("New conversation") {
                if usePlan {
                    Text("OpenAI receives what you type here, this conversation’s history, tool descriptions and results. Earlier chats and drafts stay separate. Eligible requests and tool follow-ups use your ChatGPT plan.")
                } else {
                    Text("\(provider.rawValue) receives what you type here, this conversation’s history, tool descriptions and results. Earlier chats and drafts stay separate. Each request can incur API charges, including follow-ups after a tool runs.")
                }
                Toggle("Include this journal", isOn: $includeJournal)
                if includeJournal {
                    Text("Results can include planet IDs, login times, web check-in status and counts, notes, buyer codes and seed visit codes. The assistant can check your connected Planet Card, the current status of the signed-in HoYoLAB check-in account, and any live prices enabled in Market. Changes you request are saved in this plan. You can ask to save a new journal page. Pictures you add to it stay on this device.")
                } else {
                    Text("Public guides only. The model can’t read or change your saved journal.")
                }
                Text("Public lookups can send names and item IDs to Miracle Parade or request HoYoLAB’s reward calendar.").font(.footnote)
            }
            if offersPlan {
                Section("OpenAI access") {
                    Picker("Use OpenAI with", selection: $preferPlan) {
                        Text("API key").tag(false)
                        Text("ChatGPT plan").tag(true)
                    }
                    .disabled(lookup != nil)
                }
            }
            if usePlan { planSection }
            else { keySection }
            if lookup != nil { ProgressView(signingIn ? String(localized: "Waiting for ChatGPT sign-in…") : String(localized: "Checking access…")) }
            if let notice { Text(notice) }
            if !models.isEmpty {
                Section("Model") {
                    Picker("Choose a model", selection: $modelID) {
                        Text("Choose").tag("")
                        ForEach(models) { model in Text(model.displayName ?? model.id).tag(model.id) }
                    }.pickerStyle(.navigationLink)
                    Text("Choose a model that supports tools. The provider may also list other models.").font(.footnote)
                    if !modelID.isEmpty {
                        Button("Start \(provider.rawValue) chat") { chatting = true }
                    }
                }
            }
        }
        .background {
            if offersPlan { CompanionWindow { planWindow = $0 }.frame(width: 0, height: 0) }
        }
        .navigationDestination(isPresented: $chatting) {
            if let model = models.first(where: { $0.id == modelID }), let access = conversationAccess {
                APIConversation(provider: provider, modelID: model.id, modelLimit: model.maxTokens,
                                access: access, includeJournal: includeJournal,
                                scope: scope, cards: cards, goals: goals, sample: sample)
            }
        }
        .alert("You’re using your ChatGPT plan", isPresented: $showPlanWelcome) {
            Button("Got it") { hasSeenPlanWelcome = true }
        } message: {
            Text("Eligible Sprout requests use your ChatGPT plan. You can manage usage in ChatGPT settings.")
        }
        .onChange(of: chatting) { active in
            if !active {
                includeJournal = false
                if usePlan { updatePlanSettings() }
            }
        }
        .onChange(of: usePlan) { selected in
            clearModels()
            if selected { updatePlanSettings() }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .background && signingIn { lookup?.cancel() }
        }
        .task {
            guard !ready else { return }
            do {
                if let stored = try await ModelKeys.shared.read(provider) {
                    key = stored
                    saved = true
                }
            } catch { notice = String(localized: "Couldn’t open Keychain. You can use a key for this conversation.") }
            ready = true
            if usePlan { updatePlanSettings() }
        }
        .onDisappear { lookup?.cancel() }
    }

    private var keySection: some View {
        Section("\(provider.rawValue) API access") {
            if provider == .claude {
                Text("Use a Claude key scoped to one workspace. Organization-wide keys need a workspace ID, which this app doesn’t send.").font(.footnote)
            }
            if saved {
                Text("Using the \(provider.rawValue) key saved on this device.")
                Button("Forget saved key", role: .destructive, action: forget)
                Text("Forgetting removes the local copy. You can revoke the key with the provider.").font(.footnote)
            } else {
                Text("To chat with \(provider.rawValue), enter an API key and list models.").font(.footnote)
                SecureField("\(provider.rawValue) API key", text: $key)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .onChange(of: key) { _ in clearModels() }
                Toggle("Save in Keychain on this device", isOn: $remember)
                    .onChange(of: remember) { _ in clearModels() }
            }
            Button("List models", action: listModels)
                .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Text("Only the selected provider receives your key. Listing models sends no journal content. Use your own API account. A chat subscription is separate.").font(.footnote)
        }
        .disabled(!ready || lookup != nil)
    }

    private var planSection: some View {
        Section("ChatGPT plan") {
            Text("Use your ChatGPT plan for eligible Sprout requests. Sign-in is saved on this device. Listing models sends no journal content.")
                .font(.footnote)
            if let accounts = planSettings?.accounts {
                if let active = planSettings?.active, active.signedIn {
                    LabeledContent("Signed in as", value: accountLabel(active))
                    if active.sharingEnabled {
                        Button("List models") { planAction { try await loadPlanModels(active.id) } }
                    } else {
                        Text(active.permissionDenied ? ModelRequestError.planPermissionDenied.playerMessage
                             : ModelRequestError.planSharingOff.playerMessage)
                        Button("Enable ChatGPT plan sharing") { signIn(active.id, consent: true) }
                            .disabled(planWindow == nil)
                    }
                    Button("Sign out of ChatGPT", role: .destructive) {
                        planAction {
                            let revoked = try await plan.signOut(active.id)
                            planSettings = try await plan.settings()
                            notice = revoked ? String(localized: "Signed out on this device.")
                                : String(localized: "Signed out on this device. To disconnect the app from your account, open ChatGPT settings.")
                        }
                    }
                } else if let active = planSettings?.active {
                    Text(accountLabel(active))
                    Text(ModelRequestError.planSignInRequired.playerMessage)
                    Button("Sign in again") { signIn(active.id) }
                        .disabled(planWindow == nil)
                }
                if !accounts.isEmpty {
                    Menu("Saved ChatGPT accounts") {
                        ForEach(accounts) { account in
                            if account.id != planSettings?.active?.id || !account.signedIn {
                                Button(accountLabel(account)) {
                                    if account.signedIn {
                                        planAction {
                                            try await plan.select(account.id)
                                            planSettings = try await plan.settings()
                                            if account.sharingEnabled { try await loadPlanModels(account.id) }
                                        }
                                    } else {
                                        signIn(account.id)
                                    }
                                }
                            }
                        }
                    }
                    .disabled(accounts.allSatisfy { $0.id == planSettings?.active?.id && $0.signedIn })
                }
                Button(planSettings?.canRetryRegistration == true
                       ? String(localized: "Retry ChatGPT sign-in") : String(localized: "Continue with ChatGPT")) { signIn(nil) }
                    .disabled(planWindow == nil)
            }
            Link("Manage usage", destination: ChatGPTPlanSession.usageURL)
            Text("Your journal and guides are still available offline. You can choose your own API key here or go back to use Sprout on device.").font(.footnote)
        }
        .disabled(lookup != nil)
    }

    private func accountLabel(_ account: ChatGPTPlanSession.Account) -> String {
        if let email = account.email, !email.isEmpty {
            return String(localized: "Account \(account.number) · \(email)")
        }
        return String(localized: "Account \(account.number)")
    }

    private func updatePlanSettings() {
        planAction { planSettings = try await plan.settings() }
    }

    private func signIn(_ account: String?, consent: Bool = false) {
        guard let planWindow else { return }
        planAction {
            signingIn = true
            defer { signingIn = false }
            try await ChatGPTPlanBrowser(window: planWindow).signIn(to: plan, account: account, consent: consent)
            let settings = try await plan.settings()
            planSettings = settings
            if let active = settings.active, active.sharingEnabled {
                try await loadPlanModels(active.id)
                showPlanWelcome = !hasSeenPlanWelcome
            }
        }
    }

    private func loadPlanModels(_ account: String) async throws {
        models = try await plan.models(account: account)
        if models.isEmpty { notice = String(localized: "This account returned no models.") }
        if models.count == 1 { modelID = models[0].id }
    }

    private func planAction(_ action: @escaping @MainActor () async throws -> Void) {
        guard lookup == nil else { return }
        clearModels()
        lookup = Task { @MainActor in
            defer { lookup = nil }
            do { try await action() }
            catch {
                if !Task.isCancelled {
                    planSettings = try? await plan.settings()
                    if let problem = error as? ModelRequestError {
                        // Keep the explanation beside its recovery button when the account records the change.
                        let active = planSettings?.active
                        if problem == .planPermissionDenied && active?.permissionDenied == true { return }
                        if problem == .planSignInRequired && active?.signedIn == false { return }
                        notice = problem.playerMessage
                    }
                    else if error is CancellationError { notice = String(localized: "ChatGPT sign-in was cancelled.") }
                    else { notice = ModelRequestError.planSignInFailed.playerMessage }
                }
            }
        }
    }

    private func clearModels() {
        models = []
        modelID = ""
        notice = nil
    }

    private func forget() {
        lookup = Task { @MainActor in
            defer { lookup = nil }
            do {
                try await ModelKeys.shared.remove(provider)
                saved = false
                remember = false
                key = ""
                clearModels()
            } catch { notice = String(localized: "Couldn’t remove the saved key. Try again with the device unlocked.") }
        }
    }

    private func listModels() {
        clearModels()
        lookup = Task { @MainActor in
            defer { lookup = nil }
            do {
                let choices = try await provider.route().models(apiKey: key)
                try Task.checkCancellation()
                guard !choices.isEmpty else { notice = String(localized: "This account returned no models."); return }
                models = choices.sorted { $0.id < $1.id }
                if remember && !saved {
                    try await ModelKeys.shared.save(key, for: provider)
                    saved = true
                }
            } catch let error as ModelRequestError { notice = error.playerMessage }
            catch {
                guard !Task.isCancelled else { return }
                notice = models.isEmpty
                    ? String(localized: "Couldn’t list models. Check the provider settings and try again.")
                    : String(localized: "Couldn’t save the key. It is still available for this conversation.")
            }
        }
    }
}

/// A trip into a linked journal view keeps the same MCP session for follow-up questions.
private final class ConversationJournal: ObservableObject {
    var session: LocalPlanetSession?

    deinit {
        if let session { Task { await session.close() } }
    }
}

private struct APIConversation: View {
    let provider: APIProvider
    let modelID: String
    let modelLimit: Int?
    let access: ConversationAccess
    let includeJournal: Bool
    let scope: PlayGoalScope
    let cards: [PlanetReading]
    let goals: PlayGoalJournal
    let sample: Bool
    @StateObject private var journal = ConversationJournal()
    @State private var catalogue: LocalPlanetSession.Catalogue?
    @State private var previous: ModelTurn?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.gameNames) private var gameNames
    @State private var pending: (turn: ModelTurn, reason: ModelTurn.Interruption)?
    @State private var messages: [JournalMessage] = []
    @State private var draft = ""
    @State private var notice: String?
    @State private var response: Task<Void, Never>?
    @State private var attempt = 0

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        ForEach(messages) { message in
                            JournalMessageRow(message: message, catalogue: catalogue, busy: response != nil,
                                              guidesOnly: !includeJournal, scope: scope, cards: cards, goals: goals, sample: sample)
                        }
                        if let notice { Text(notice).foregroundStyle(.secondary) }
                        if catalogue == nil {
                            if notice == nil { ProgressView("Opening local tools…") }
                            else { Button("Try opening again") { attempt += 1 } }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding()
                }
                .onChange(of: messages.last?.id) { _ in scroll.show(messages.last) }
            }
            if let catalogue {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Text(includeJournal
                         ? String(localized: "\(modelID) · Journal included")
                         : String(localized: "\(modelID) · Public guides only"))
                        .font(.caption).foregroundStyle(.secondary)
                    if access.usesPlan {
                        HStack {
                            Text("Using ChatGPT plan").font(.caption)
                            if pending?.reason.reachedChatGPTLimit != true {
                                Link("Manage usage", destination: ChatGPTPlanSession.usageURL).font(.caption)
                            }
                        }
                    }
                    if let response {
                        ProgressView("Waiting for \(provider.rawValue)…")
                        Button("Stop response") { response.cancel() }
                    } else if let pending {
                        Text(pending.reason.playerMessage).font(.callout)
                        if pending.reason.reachedChatGPTLimit {
                            Link("Manage usage", destination: ChatGPTPlanSession.usageURL).buttonStyle(.borderedProminent)
                        }
                        if pending.reason.allowsRequest {
                            if access.usesPlan {
                                Text("Uses completed results. The next request uses your ChatGPT plan.").font(.footnote)
                            } else {
                                Text("Uses completed results. Another request may be billed.").font(.footnote)
                            }
                            Button(pending.reason.action == .retry ? String(localized: "Retry request") : String(localized: "Continue answer")) {
                                run(pending.turn)
                            }
                        }
                        if pending.reason.action == .settings {
                            if access.usesPlan {
                                Button("ChatGPT plan settings") { dismiss() }
                            } else {
                                Button("Change API key or model") { dismiss() }
                            }
                        } else {
                            Button("Start a new question") {
                                self.pending = nil
                                messages.append(JournalMessage(speaker: "Journal", text: String(localized: "Earlier messages stay here for reference.")))
                            }
                            if access.usesPlan {
                                Button("ChatGPT plan settings") { dismiss() }
                            }
                        }
                    } else {
                        TextField(includeJournal ? String(localized: "Ask about this planet") : String(localized: "Ask about a public guide"), text: $draft, axis: .vertical)
                            .accessibilityLabel(includeJournal ? String(localized: "Ask about this planet") : String(localized: "Ask about a public guide"))
                            .textFieldStyle(.roundedBorder).lineLimit(1...4)
                            .accessibilityIdentifier("api-question")
                        Button("Send to \(provider.rawValue)") { send(catalogue) }
                            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }.padding()
            }
        }
        .navigationTitle(provider.rawValue).navigationBarTitleDisplayMode(.inline)
        .task(id: attempt) {
            guard catalogue == nil else { return }
            notice = nil
            do {
                let opened: LocalPlanetSession
                if includeJournal {
                    let shop = sample ? try HomeShopReading.bundledSample() : nil
                    let marketRefresh = ForegroundMarket.refreshAction(sample: sample)
                    let cardRefresh = await PlanetCardBrowser.refreshAction(in: scope, includeNames: false, sample: sample)
                    var current = cards
                    if !sample, let connected = try? await DeviceJournal.connectedCards.connectedReadings(in: scope) {
                        current = connected.map(\.withoutProfileNames)
                    }
                    opened = try await LocalPlanetSession.open(in: scope, readings: current, goals: goals,
                                                               homeShop: shop, samplePrices: sample, deviceMoveIn: false, checkIn: .device,
                                                               pageWriter: .device,
                                                               shopJournal: sample ? nil : .appDisplay,
                                                               priceNoticeSettings: { await PriceWatchAlerts.settings() },
                                                               marketRefresh: marketRefresh,
                                                               cardRefresh: cardRefresh,
                                                               checkInRefresh: PlanetCardBrowser.checkInAction(in: scope, sample: sample),
                                                               displayAdviceCards: true,
                                                               catchServer: { [scope, sample] in sample ? nil : GameServerChoice.saved(for: scope) })
                } else {
                    opened = try await LocalPlanetSession.openGuides(catchServer: { GameServerChoice.saved(for: .personal) })
                }
                do {
                    let tools = try await opened.catalogue()
                    try Task.checkCancellation()
                    journal.session = opened
                    catalogue = tools
                } catch { await opened.close(); throw error }
            } catch { if !Task.isCancelled { notice = String(localized: "Couldn’t open local journal tools.") } }
        }
        .onDisappear { response?.cancel() }
    }

    private func send(_ catalogue: LocalPlanetSession.Catalogue) {
        let prompt = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, response == nil else { return }
        draft = ""
        if !sample, let request = ReminderRequest(prompt, playerLanguage: PlayerLanguage.identifier) {
            messages.append(JournalMessage(speaker: "You", text: prompt, permitsJournalSave: false, localReminder: true))
            response = Task { @MainActor in
                defer { response = nil }
                let answer = await SproutReminders.answer(request, language: gameNames.code)
                messages.append(JournalMessage(speaker: "Sprout", text: answer, permitsJournalSave: false, localReminder: true))
            }
            return
        }
        messages.append(JournalMessage(speaker: "You", text: prompt))
        if let previous {
            response = Task { @MainActor in
                do {
                    let next = try await previous.followUp(prompt)
                    try Task.checkCancellation()
                    run(next)
                } catch {
                    response = nil
                    draft = prompt
                    notice = String(localized: "Couldn’t start a follow-up. Your question is still here.")
                }
            }
        } else {
            let route: ModelTurn.Provider = access.usesPlan ? .chatGPTPlan : provider.route(modelLimit: modelLimit)
            run(ModelTurn(provider: route, model: modelID, prompt: prompt,
                          catalogue: catalogue, replyLanguage: PlayerLanguage.identifier))
        }
    }

    private func requestAnswer(_ turn: ModelTurn) async throws -> String {
#if targetEnvironment(simulator)
        if sample && ProcessInfo.processInfo.arguments.contains("-ReviewAPIContinuation") {
            return try await turn.run { body in
                let request = try JSONSerialization.jsonObject(with: body) as? [String: Any]
                let input = request?["input"] as? [[String: Any]]
                let event: String
                if input?.count == 1 {
                    event = #"{"type":"response.incomplete","response":{"status":"incomplete","incomplete_details":{"reason":"max_output_tokens"},"output":[{"type":"message","content":[{"type":"output_text","text":"Pick plums."}]}]}}"#
                } else if input?.count == 3, input?.dropFirst().first?["content"] as? String == "Pick plums." {
                    event = #"{"type":"response.completed","response":{"status":"completed","output":[{"type":"message","content":[{"type":"output_text","text":"Then plant."}]}]}}"#
                } else {
                    throw ModelRequestError.accessDenied
                }
                return Data("data: \(event)\n\n".utf8)
            }
        }
#endif
        switch access {
        case .key(let key): return try await turn.run(apiKey: key)
        case .chatGPTPlan(let account): return try await turn.run(chatGPTPlan: .device, account: account)
        }
    }

    private func run(_ turn: ModelTurn) {
        notice = nil
        pending = nil
        previous = nil
        response = Task { @MainActor in
            defer { response = nil }
            let initial = await turn.receipts.count
            do {
                let answer = try await requestAnswer(turn)
                let readings = Array((await turn.receipts).dropFirst(initial))
                messages.append(JournalMessage(speaker: provider.rawValue, text: answer, readings: readings))
                previous = turn
            } catch {
                let readings = Array((await turn.receipts).dropFirst(initial))
                if !readings.isEmpty {
                    messages.append(JournalMessage(speaker: "Journal", text: readings.map(\.text).joined(separator: "\n"), readings: readings))
                }
                if let reason = await turn.interruption {
                    if !reason.partialText.isEmpty {
                        messages.append(JournalMessage(speaker: provider.rawValue, text: reason.partialText))
                    }
                    pending = (turn, reason)
                } else {
                    notice = String(localized: "This conversation ended. Check any results before asking again.")
                }
            }
        }
    }
}
