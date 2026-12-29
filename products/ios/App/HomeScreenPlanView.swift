import PlanetCore
import SwiftUI
import WidgetKit

/// Remember the server a player chose, so the clock screens and the widget don't ask again.
/// Planets in one game region share a provider server code and therefore one daily reset.
enum GameServerChoice {
    private static func key(_ scope: PlayGoalScope) -> String { "gameServer." + (scope.role?.server ?? "personal") }

    static func saved(for scope: PlayGoalScope) -> BeforeResetGuide.Server? {
        UserDefaults.standard.string(forKey: key(scope)).flatMap(BeforeResetGuide.Server.init(rawValue:))
    }

    /// The player's own choice, or the server a reading of this planet names.
    static func known(for scope: PlayGoalScope) -> BeforeResetGuide.Server? {
        saved(for: scope) ?? scope.role.flatMap { BeforeResetGuide.Server(region: $0.server) }
    }

    static func save(_ server: BeforeResetGuide.Server?, for scope: PlayGoalScope) {
        UserDefaults.standard.set(server?.rawValue, forKey: key(scope))
    }
}

/// Copies the plan last opened in Today to the Home Screen when the player leaves the app.
@MainActor final class HomeScreenPlanUpdate: ObservableObject {
    static let shared = HomeScreenPlanUpdate()
    private static let scopeKey = "homeScreenPlanScope"
    @Published private(set) var preview: HomeScreenPlan?
    private weak var draft: TodayVisitDraft?
    private var names = GameNames(language: GameLanguage.selected)

    func use(_ names: GameNames) async {
        self.names = names
        if scope != nil { await save() }
    }

    var scope: PlayGoalScope? {
        UserDefaults.standard.data(forKey: Self.scopeKey).flatMap { try? JSONDecoder().decode(PlayGoalScope.self, from: $0) }
    }

    func opened(_ scope: PlayGoalScope, draft: TodayVisitDraft) {
        self.draft = draft
        UserDefaults.standard.set(try? JSONEncoder().encode(scope), forKey: Self.scopeKey)
    }

    /// Keep the previous dated copy if a journal can't be read. Forget it once its planet is gone.
    @discardableResult func save() async -> HomeScreenPlan? {
        guard let file = HomeScreenPlanFile.device, let scope else { return nil }
        defer { WidgetCenter.shared.reloadTimelines(ofKind: JournalWidgetRoute.planKind) }
        do {
            let latest = try await DeviceJournal.savedReadings(in: scope, limit: 1).first
            guard scope == .personal || latest != nil else {
                try file.remove()
                preview = nil
                UserDefaults.standard.removeObject(forKey: Self.scopeKey)
                return nil
            }
            let plan = try await PlayGoalJournal.device.read(scope)
            let visit = draft?.scope == scope ? draft : nil
            let shown = plan.homeScreenPlan(named: latest?.planetName, server: GameServerChoice.saved(for: scope),
                                            skipping: visit?.allSkipped ?? [], firstGoalID: visit?.firstGoalID,
                                            estimates: visit?.estimates ?? [:], names: names)
            try file.write(shown)
            preview = shown
            return shown
        } catch {
            preview = try? file.read()
            return preview
        }
    }
}

/// Open the plan shown in the widget, even when another planet was visited since.
struct HomeScreenPlanDestination: View {
    let files: DeviceJournal
    let cards: DeviceJournal
    let planets: [FirstMoveView.Planet]
    let initial: FirstMoveView.Planet?
    @State private var chosen: FirstMoveView.Planet?
    @State private var loaded = false

    var body: some View {
        Group {
            if loaded {
                FirstMoveView(files: files, cards: cards, planets: planets, initial: chosen)
            } else {
                ProgressView("Opening your visit…")
            }
        }
        .task {
            guard !loaded else { return }
            let scope = HomeScreenPlanUpdate.shared.scope
            chosen = scope == .personal ? nil : initial
            for planet in planets where planet.role == scope?.role {
                let journal = planet.origin == .planetCard ? cards : files
                if let id = try? await journal.journalID(), id == scope?.journalID { chosen = planet }
            }
            loaded = true
        }
    }
}

/// Show what the widget will say, with the one choice it needs.
struct HomeScreenPlanView: View {
    @ObservedObject private var update = HomeScreenPlanUpdate.shared
    @State private var scope: PlayGoalScope?
    @State private var server: BeforeResetGuide.Server?
    @State private var loaded = false

    var body: some View {
        GuideRoom {
            Section {
                VStack(spacing: 14) {
                    preview(wide: true)
                    preview(wide: false).frame(width: 158)
                    lockScreenPreview
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                .accessibilityIdentifier("home-screen-plan-preview")
            } footer: {
                Text("Shows the plan you last opened in Today, with your usual play time. It updates when you leave the app and always says which day it’s from.")
            }
            if let scope {
                Section {
                    Picker("Server", selection: $server) {
                        Text("Unknown").tag(BeforeResetGuide.Server?.none)
                        ForEach(BeforeResetGuide.Server.allCases, id: \.self) { server in
                            Text(server.displayName).tag(Optional(server))
                        }
                    }
                } footer: {
                    Text("Choose your server to see the time until the daily reset on the medium widget.")
                }
            }
            GuideSection("Add it") {
                Text("Touch and hold an empty place on your Home Screen, choose Edit, then Add Widget. Search for Dear Planet and pick Your next step.")
                Text("For the Lock Screen, touch and hold it, choose Customize, then tap the row below the clock or the line above it.")
            }
        }
        .onChange(of: server) { choice in
            guard loaded, let scope else { return }
            GameServerChoice.save(choice, for: scope)
            Task { await update.save() }
        }
        .navigationTitle("Home Screen widget")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await update.save()
            scope = HomeScreenPlanUpdate.shared.scope
            server = scope.flatMap(GameServerChoice.saved(for:))
            loaded = true
        }
    }

    private var lockScreenPreview: some View {
        LockScreenPlanLine(plan: update.preview, date: .now, inline: false)
            .foregroundStyle(.white)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .frame(width: 186, height: 74)
            .background(Color(red: 0.10, green: 0.12, blue: 0.29), in: RoundedRectangle(cornerRadius: 16))
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("On the Lock Screen: \(update.preview?.steps.first?.title ?? String(localized: "no step yet"))")
            .accessibilityIdentifier("lock-screen-plan-preview")
    }

    private func preview(wide: Bool) -> some View {
        HomeScreenPlanCard(plan: update.preview, date: .now, wide: wide)
            .padding(16)
            .frame(height: 158)
            .background(HomeScreenPlanSky(wide: wide))
            .clipShape(RoundedRectangle(cornerRadius: 22))
            .accessibilityElement(children: .combine)
    }
}
