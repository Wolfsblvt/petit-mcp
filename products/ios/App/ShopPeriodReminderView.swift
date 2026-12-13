import PlanetCore
import SwiftUI
import UIKit
import UserNotifications

/// One device-local reminder for the player's chosen home shop period.
struct ShopPeriodReminderView: View {
    let reading: HomeShopReading
    @Environment(\.scenePhase) private var scenePhase
    private struct Scheduled {
        let time: Date
        let periodEnd: Date
    }

    @State private var scheduled: Scheduled?
    @State private var feedback: String?
    #if targetEnvironment(simulator)
    @State private var failureDetails = ""
    #endif
    @State private var busy = false
    @State private var needsSettings = false

    private static let identifier = "home-shop-period"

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
                            Text("For the previously saved period ending " + pending.periodEnd.formatted() + ".")
                        }
                        Button("Cancel reminder") {
                            Self.cancelReminder()
                            self.scheduled = nil
                            feedback = "Reminder canceled."
                        }
                    }
                    if !available.isEmpty {
                        Menu(pending == nil ? "Remind me before bids expire" : "Change reminder") {
                            ForEach(available, id: \.self) { minutes in
                                Button(minutes == 1 ? "1 minute before" : "\(minutes) minutes before") {
                                    busy = true
                                    Task { await schedule(minutesBeforeEnd: minutes) }
                                }
                            }
                        }
                    }
                    if let feedback {
                        Text(feedback).font(.footnote)
                            #if targetEnvironment(simulator)
                            .accessibilityIdentifier(failureDetails)
                            #endif
                    }
                    if needsSettings, let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                        Link("Open notification settings", destination: url)
                    }
                }
                .disabled(busy)
            }
        }
        .task(id: scenePhase) {
            if scenePhase == .active { await readPendingReminder() }
        }
    }

    private func readPendingReminder() async {
        let requests = await UNUserNotificationCenter.current().pendingNotificationRequests()
        guard let request = requests.first(where: { $0.identifier == Self.identifier }),
              let trigger = request.trigger as? UNCalendarNotificationTrigger,
              let time = trigger.nextTriggerDate(),
              let end = request.content.userInfo["periodEnd"] as? Double else {
            scheduled = nil
            return
        }
        scheduled = Scheduled(time: time, periodEnd: Date(timeIntervalSince1970: end))
    }

    private func explainFailure(_ error: Error, fallback: String) async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        #if targetEnvironment(simulator)
        // Keep the system's reason in test diagnostics without logging notification content.
        let failure = error as NSError
        failureDetails = "\(failure.domain) \(failure.code), authorization \(settings.authorizationStatus.rawValue)"
        #endif
        needsSettings = settings.authorizationStatus == .denied
        feedback = needsSettings ? "Allow notifications in Settings to schedule a reminder." : fallback
    }

    private func schedule(minutesBeforeEnd: Int) async {
        defer { busy = false }
        let center = UNUserNotificationCenter.current()
        needsSettings = false
        feedback = nil
        #if targetEnvironment(simulator)
        failureDetails = ""
        #endif
        do {
            guard try await center.requestAuthorization(options: [.alert, .sound]) else {
                needsSettings = true
                feedback = "Allow notifications in Settings to schedule a reminder."
                return
            }
        } catch {
            await explainFailure(error, fallback: "Couldn’t confirm notification permission. Try again.")
            return
        }
        do {
            guard let end = reading.endsAt, let triggerDate = reading.reminderDate(minutesBeforeEnd: minutesBeforeEnd, at: .now) else {
                feedback = "That reminder time has passed."
                return
            }
            let content = UNMutableNotificationContent()
            content.title = "Home crop bids are ending"
            content.body = "The price period in your saved shop reading ends at " + end.formatted() + "."
            content.sound = .default
            content.userInfo = ["periodEnd": end.timeIntervalSince1970]
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .gmt
            let components = calendar.dateComponents([.timeZone, .year, .month, .day, .hour, .minute, .second], from: triggerDate)
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            try await center.add(UNNotificationRequest(identifier: Self.identifier, content: content, trigger: trigger))
            await readPendingReminder()
            if scheduled == nil { feedback = "The reminder is no longer pending." }
        } catch {
            // A failed change may have left the previous request in place.
            await readPendingReminder()
            let message = scheduled == nil ? "Couldn’t schedule the reminder. Try again."
                                           : "Couldn’t confirm the change. Check the scheduled time above."
            await explainFailure(error, fallback: message)
        }
    }
}
