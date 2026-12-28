import PlanetCore
import SwiftUI
import UIKit
import UserNotifications

/// One device-local reminder for the player's chosen home shop period.
struct ShopPeriodReminderView: View {
    let reading: HomeShopReading
    @Environment(\.scenePhase) private var scenePhase
    private struct Scheduled: Equatable {
        let time: Date
        let periodEnd: Date
    }

    @State private var scheduled: Scheduled?
    @State private var retry: Scheduled?
    @State private var feedback: String?
    #if targetEnvironment(simulator)
    @State private var failureDetails = ""
    #endif
    @State private var busy = false
    @State private var needsSettings = false

    nonisolated static let identifier = "home-shop-period"

    static func cancelReminder() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [identifier])
    }
    private let leadMinutes = [1, 5, 15, 60]

    var body: some View {
        let boundaries = leadMinutes.compactMap { reading.endsAt?.addingTimeInterval(-Double($0) * 60) }
        TimelineView(.explicit(([Date.now, reading.observedAt] + boundaries + [scheduled?.time].compactMap { $0 }).sorted())) { context in
            let available = leadMinutes.filter { reading.reminderDate(minutesBeforeEnd: $0, at: context.date) != nil }
            let pending = scheduled.flatMap { $0.time > context.date ? $0 : nil }
            if !available.isEmpty || pending != nil || feedback != nil {
                Section("Price period reminder") {
                    if let pending {
                        LabeledContent("Scheduled for", value: pending.time.formatted())
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("Scheduled for")
                            .accessibilityValue(pending.time.formatted())
                            .accessibilityIdentifier("shop-reminder-time")
                        if pending.periodEnd != reading.endsAt {
                            Text("For the previously saved period ending \(pending.periodEnd.formatted(.dateTime.locale(PlayerLanguage.locale))).")
                        }
                        Button("Cancel reminder", action: cancel)
                    }
                    if !available.isEmpty {
                        Menu(pending == nil ? String(localized: "Remind me before bids expire") : String(localized: "Change reminder")) {
                            ForEach(available, id: \.self) { minutes in
                                Button(minutes == 1 ? String(localized: "1 minute before") : String(localized: "\(minutes) minutes before", locale: PlayerLanguage.locale)) {
                                    choose(minutesBeforeEnd: minutes)
                                }
                            }
                        }
                    }
                    if let retry, retry.periodEnd == reading.endsAt, retry.time > context.date {
                        if needsSettings {
                            Text("Allow notifications in Settings to schedule a reminder.").font(.footnote)
                            if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                                Link("Open notification settings", destination: url)
                            }
                        } else {
                            Text(pending == nil ? String(localized: "Couldn’t confirm the reminder.") : String(localized: "Couldn’t confirm the change. Check the scheduled time above."))
                                .font(.footnote)
                                #if targetEnvironment(simulator)
                                .accessibilityIdentifier(failureDetails)
                                #endif
                            Button("Retry for \(retry.time.formatted(.dateTime.locale(PlayerLanguage.locale)))") { schedule(retry) }
                                .accessibilityIdentifier("retry-shop-reminder")
                        }
                    } else if let feedback {
                        Text(feedback).font(.footnote)
                    }
                }
                .disabled(busy)
            }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active, !busy else { return }
            let pending = await pendingReminder()
            guard !Task.isCancelled, !busy else { return }
            scheduled = pending
            if needsSettings {
                let settings = await UNUserNotificationCenter.current().notificationSettings()
                guard !Task.isCancelled, !busy else { return }
                needsSettings = settings.authorizationStatus == .denied
            }
            if let retry, retry == pending, !needsSettings { clearFeedback() }
        }
    }

    private func pendingReminder() async -> Scheduled? {
        let requests = await UNUserNotificationCenter.current().pendingNotificationRequests()
        guard let request = requests.first(where: { $0.identifier == Self.identifier }),
              let trigger = request.trigger as? UNCalendarNotificationTrigger,
              let time = trigger.nextTriggerDate(),
              let end = request.content.userInfo["periodEnd"] as? Double else {
            return nil
        }
        return Scheduled(time: time, periodEnd: Date(timeIntervalSince1970: end))
    }

    private func clearFeedback() {
        feedback = nil
        retry = nil
        needsSettings = false
        #if targetEnvironment(simulator)
        failureDetails = ""
        #endif
    }

    private func cancel() {
        busy = true
        clearFeedback()
        Task {
            defer { busy = false }
            Self.cancelReminder()
            scheduled = await pendingReminder()
            feedback = scheduled == nil ? String(localized: "Reminder canceled.") : String(localized: "Still scheduled. Try canceling again.")
        }
    }

    private func choose(minutesBeforeEnd minutes: Int) {
        guard let end = reading.endsAt, let time = reading.reminderDate(minutesBeforeEnd: minutes, at: .now) else {
            clearFeedback()
            feedback = String(localized: "That reminder time has passed.")
            return
        }
        schedule(Scheduled(time: time, periodEnd: end))
    }

    private func schedule(_ requested: Scheduled) {
        busy = true
        clearFeedback()
        Task {
            defer { busy = false }
            let center = UNUserNotificationCenter.current()
            do {
                let settings = await center.notificationSettings()
                if settings.authorizationStatus == .notDetermined || settings.authorizationStatus == .provisional {
                    let allowed = try await center.requestAuthorization(options: [.alert, .sound])
                    needsSettings = !allowed
                } else {
                    needsSettings = settings.authorizationStatus == .denied
                }
                guard requested.time > .now else {
                    feedback = String(localized: "That reminder time has passed.")
                    return
                }
                if !needsSettings {
                    try await center.add(request(for: requested))
                }
            } catch {
                let settings = await center.notificationSettings()
                needsSettings = settings.authorizationStatus == .denied
                #if targetEnvironment(simulator)
                if ProcessInfo.processInfo.environment["JOURNAL_TEST_HOME_SHOP"] != nil {
                    let failure = error as NSError
                    failureDetails = String(localized: "\(failure.domain) \(failure.code), authorization \(settings.authorizationStatus.rawValue), \(failure.localizedDescription)", locale: PlayerLanguage.locale)
                }
                #endif
            }
            // Even after an error, the system may have kept either the old or the new request.
            scheduled = await pendingReminder()
            if scheduled != requested || needsSettings {
                retry = requested
            }
        }
    }

    private func request(for reminder: Scheduled) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        let end = reminder.periodEnd.formatted(Date.FormatStyle(date: .numeric, time: .shortened).locale(PlayerLanguage.locale))
        content.title = String(localized: "Home crop bids are ending")
        content.body = String(localized: "The price period in your saved shop reading ends at \(end).")
        content.sound = .default
        content.userInfo = ["periodEnd": reminder.periodEnd.timeIntervalSince1970]
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let components = calendar.dateComponents([.timeZone, .year, .month, .day, .hour, .minute, .second], from: reminder.time)
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        return UNNotificationRequest(identifier: Self.identifier, content: content, trigger: trigger)
    }
}
