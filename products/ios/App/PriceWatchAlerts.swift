import PlanetCore
import SwiftUI
import UIKit
import UserNotifications

extension GameNames {
    /// Keep the watch's tool prose separate from the label displayed in the app.
    func playerWatch(_ watch: PriceWatch) -> String {
        guard PlayerLanguage.locale.language.languageCode?.identifier != "en" else { return self.watch(watch) }
        let name = playerMarket(watch.itemID, fallback: watch.name)
        let amount = watch.minimum.formatted(.number.locale(PlayerLanguage.locale))
        return String(localized: "\(name) [\(watch.itemID)] · target \(amount) Dough per unit")
    }
}

/// Only a successful shop check calls this. Opening a saved display never replays old prices.
@MainActor
enum PriceWatchAlerts {
    nonisolated static let prefix = "price-watch."

    static func settings() async -> PriceNoticeSettings {
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["JOURNAL_TEST_DENY_PRICE_ALERTS"] == "1" {
            return PriceNoticeSettings(allowed: false, liveChecks: false, backgroundChecks: false)
        }
        #endif
        let current = await UNUserNotificationCenter.current().notificationSettings()
        let allowed = current.authorizationStatus == .authorized && current.alertSetting == .enabled
        let defaults = UserDefaults.standard
        return PriceNoticeSettings(
            allowed: allowed,
            liveChecks: defaults.string(forKey: HomeShopJournal.deviceRefreshGrantKey) != nil,
            backgroundChecks: defaults.bool(forKey: BackgroundReadings.enabledKey)
                && UIApplication.shared.backgroundRefreshStatus == .available
        )
    }

    /// Only the player's switch can request permission. A denied request leaves the target intact.
    static func allowNotifications() async throws -> PriceNoticeSettings {
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["JOURNAL_TEST_DENY_PRICE_ALERTS"] == "1" {
            return await settings()
        }
        #endif
        let center = UNUserNotificationCenter.current()
        let current = await center.notificationSettings()
        if current.authorizationStatus == .notDetermined || current.authorizationStatus == .provisional {
            _ = try await center.requestAuthorization(options: [.alert])
        }
        return await settings()
    }

    static func check(_ reading: HomeShopReading, allowed: @Sendable () -> Bool = { true }) async {
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-ReviewSampleBoard") { return }
        #endif
        let journal = PlayGoalJournal.device
        guard let plan = try? await journal.read(.personal) else { return }
        let watches = plan.watches.filter(plan.notifies)
        guard !watches.isEmpty else { return }
        let names = await CatalogueReader.shared.savedNames(GameLanguage.selected) ?? GameNames()
        let center = UNUserNotificationCenter.current()
        for watch in watches {
            let current = await settings()
            guard !Task.isCancelled, allowed(),
                  let notice = try? await journal.claimPriceNotice(itemID: watch.itemID, reading: reading, at: .now,
                                                                 settings: current)
            else { continue }
            let identifier = prefix + notice.itemID + "." + String(notice.periodEnd.timeIntervalSince1970)
            do {
                let content = UNMutableNotificationContent()
                let crop = reading.watchableCrops.first { $0.itemID == notice.itemID }
                let fallback = crop?.label ?? String(localized: "Crop \(notice.itemID)")
                content.title = names.playerMarket(notice.itemID, fallback: fallback)
                let price = notice.price.formatted(.number.locale(PlayerLanguage.locale))
                content.body = String(localized: "Your price was met · \(price) Dough per unit")
                content.userInfo = ["priceNotice": try JSONEncoder().encode(notice)]
                let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
                // The board can expire during the journal write. Recheck before handing it to iOS.
                guard !Task.isCancelled, allowed(), Date.now < notice.endsAt else {
                    try await journal.releasePriceNotice(notice)
                    continue
                }
                try await center.add(request)
            } catch {
                // A failed call can still have reached Notification Center.
                let delivered = await center.deliveredNotifications()
                if !delivered.contains(where: { $0.request.identifier == identifier }) {
                    try? await journal.releasePriceNotice(notice)
                }
            }
        }
    }

    nonisolated static func notice(from request: UNNotificationRequest) -> PriceNotice? {
        guard request.identifier.hasPrefix(prefix), let data = request.content.userInfo["priceNotice"] as? Data else {
            return nil
        }
        return try? JSONDecoder().decode(PriceNotice.self, from: data)
    }
}

/// The alert is a dated observation. A later reading or a removed target can change today's advice.
struct PriceNoticeView: View {
    let notice: PriceNotice
    let crop: String
    @State private var watch: PriceWatch? = nil
    @State private var reading: HomeShopReading? = nil
    @State private var failure: String? = nil

    var body: some View {
        GuideRoom {
            GuideSection("Price found") {
                Text(crop + " [\(notice.itemID)]").font(.headline)
                Text("\(notice.price) Dough per unit").font(.title3.weight(.semibold))
                Text("Observed \(notice.observedAt.formatted(.dateTime.locale(PlayerLanguage.locale)))")
                TimelineView(.explicit([Date.now, notice.endsAt].sorted())) { context in
                    if context.date < notice.endsAt {
                        Text("Bid ends \(notice.endsAt.formatted(.dateTime.locale(PlayerLanguage.locale)))")
                    } else {
                        Text("Bid ended \(notice.endsAt.formatted(.dateTime.locale(PlayerLanguage.locale)))")
                    }
                }
            }
            if let watch {
                GuideSection("Your target") {
                    Text("\(watch.minimum) Dough per unit")
                    if let reading {
                        Text("Latest shop display \(reading.observedAt.formatted(.dateTime.locale(PlayerLanguage.locale)))")
                        TimelineView(.explicit(([Date.now] + reading.priceChanges()).sorted())) { context in
                            MarketAdviceView(advice: watch.evaluate(reading, at: context.date, language: .player).advice)
                        }
                    }
                    NavigationLink("Price watches") {
                        PriceWatchesView(reading: reading, journal: .device, sample: false, initialGrade: notice.itemID)
                    }
                }
            }
            if let failure { Text(failure) }
            Text("Confirm the bid in game before travelling.").font(.footnote)
        }
        .navigationTitle("Price watch")
        .task {
            do {
                watch = try await PlayGoalJournal.device.read(.personal).watches.first { $0.itemID == notice.itemID }
                reading = try await HomeShopJournal.appDisplay.read()
                if watch == nil { failure = String(localized: "This watch is no longer saved.") }
            } catch { failure = String(localized: "Couldn’t open the latest target or shop display.") }
        }
    }
}
