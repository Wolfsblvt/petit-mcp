import PlanetCore
import SwiftUI
import UIKit
import UserNotifications

/// Device-local receipt for one reminder. The request keeps a copy for readback after interruption.
struct CalendarReminder: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let occasion: ReminderOccasion
    let daysBefore, hour, minute: Int
    let time: Date

    var notificationID: String { Self.prefix + id.uuidString }
    nonisolated static let prefix = "calendar-reminder/"
    nonisolated static let receiptKey = "calendarReminder"

    var timeLabel: String {
        time.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(PlayerLanguage.locale))
    }

    nonisolated static func receipt(from request: UNNotificationRequest) -> Self? {
        guard request.identifier.hasPrefix(prefix),
              let data = request.content.userInfo[receiptKey] as? Data,
              let receipt = try? JSONDecoder().decode(Self.self, from: data),
              receipt.notificationID == request.identifier else { return nil }
        return receipt
    }
}

extension ReminderOccasion {
    /// The original title and timestamp still identify the published occasion and match reminder requests.
    var playerSubject: String {
        switch key.kind {
        case .birthday: String(localized: "\(title)’s birthday")
        case .season: String(localized: "\(title) season")
        case .event, .launchReward: title
        }
    }

    var playerPublishedLabel: String {
        guard PlayerLanguage.locale.language.languageCode?.identifier != "en" else { return publishedLabel }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        guard let day = formatter.date(from: publishedDay) else { return publishedLabel }
        var format = Date.FormatStyle(date: .long, time: .omitted).locale(PlayerLanguage.locale)
        format.timeZone = .gmt
        let date = day.formatted(format)
        let clock = String(published.dropFirst(11))
        if key.kind == .season {
            let time = clock.isEmpty ? date : date + " · " + clock
            return String(localized: "\(time) (game server)")
        }
        return clock.isEmpty ? date : date + " · " + clock
    }

    var playerTimingLabel: String {
        let date = playerPublishedLabel
        return key.kind == .birthday ? String(localized: "Published birthday · \(date)")
                                     : String(localized: "Published end · \(date)")
    }
}

@MainActor
final class CalendarReminders: ObservableObject {
    static let device = CalendarReminders()
    @Published private(set) var saved: [CalendarReminder] = []
    @Published private(set) var pendingIDs: Set<UUID> = []
    @Published private(set) var notificationsOff = false
    @Published private(set) var busy = false
    private let storageKey = "CalendarReminderReceipts"
    private let center = UNUserNotificationCenter.current()

    enum Failure: LocalizedError, PlayerFacingError {
        case chooseAnotherTime, permission, unconfirmed, busy

        var errorDescription: String? { playerMessage }

        var playerMessage: String {
            switch self {
            case .chooseAnotherTime: String(localized: "Choose a future reminder time that fits this date.")
            case .permission: String(localized: "Allow notifications in Settings to schedule a reminder.")
            case .unconfirmed: String(localized: "Couldn’t confirm the change. Check Reminders and try again.")
            case .busy: String(localized: "A reminder is still changing. Try again in a moment.")
            }
        }
    }

    private init() {
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let receipts = try? JSONDecoder().decode([CalendarReminder].self, from: data) {
            saved = receipts
        }
    }

    func reminder(for key: ReminderOccasion.Key) -> CalendarReminder? {
        saved.first { $0.occasion.key == key }
    }

    func refresh() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        let settings = await center.notificationSettings()
        notificationsOff = settings.authorizationStatus == .denied
        await reconcile()
    }

    private func persist(_ receipts: [CalendarReminder]) {
        guard saved != receipts, let data = try? JSONEncoder().encode(receipts) else { return }
        UserDefaults.standard.set(data, forKey: storageKey)
        saved = receipts
    }

    private func reconcile() async {
        let requests = await center.pendingNotificationRequests()
        let pending = requests.compactMap { request -> CalendarReminder? in
            guard let receipt = CalendarReminder.receipt(from: request),
                  let trigger = request.trigger as? UNCalendarNotificationTrigger,
                  trigger.nextTriggerDate() == receipt.time else { return nil }
            return receipt
        }
        let keys = Set(pending.map(\.occasion.key))
        pendingIDs = Set(pending.map(\.id))
        persist((saved.filter { !keys.contains($0.occasion.key) } + pending).sorted { $0.time < $1.time })
    }

    func schedule(_ occasion: ReminderOccasion, daysBefore: Int, hour: Int, minute: Int) async throws -> CalendarReminder {
        guard !busy else { throw Failure.busy }
        guard let time = occasion.notificationTime(daysBefore: daysBefore, hour: hour, minute: minute) else {
            throw Failure.chooseAnotherTime
        }
        busy = true
        defer { busy = false }
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .notDetermined {
            notificationsOff = !(try await center.requestAuthorization(options: [.alert, .sound]))
        } else {
            notificationsOff = settings.authorizationStatus == .denied
        }
        guard !notificationsOff else { throw Failure.permission }
        guard time > .now else { throw Failure.chooseAnotherTime }
        try Task.checkCancellation()
        // Recover an accepted request before choosing which identifier to replace.
        await reconcile()
        let previous = reminder(for: occasion.key)
        // Reusing a delivered identifier can immediately alert again. Only replace a pending request.
        let id = previous.flatMap { pendingIDs.contains($0.id) ? $0.id : nil } ?? UUID()
        let receipt = CalendarReminder(id: id, occasion: occasion, daysBefore: daysBefore, hour: hour, minute: minute, time: time)
        let content = UNMutableNotificationContent()
        content.title = occasion.title
        content.body = occasion.key.kind == .birthday ? String(localized: "Birthday reminder") : String(localized: "Calendar reminder")
        content.sound = .default
        content.userInfo = [CalendarReminder.receiptKey: try JSONEncoder().encode(receipt)]
        // The preview and receipt specify one exact instant, including when the phone later travels.
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        let date = utc.dateComponents([.timeZone, .year, .month, .day, .hour, .minute, .second], from: time)
        let trigger = UNCalendarNotificationTrigger(dateMatching: date, repeats: false)
        do {
            try await center.add(UNNotificationRequest(identifier: receipt.notificationID, content: content, trigger: trigger))
        } catch {
            // Read back first: iOS can retain the old request after a failed change.
            await reconcile()
            if reminder(for: occasion.key) == receipt, pendingIDs.contains(receipt.id) { return receipt }
            throw error
        }
        await reconcile()
        guard reminder(for: occasion.key) == receipt, pendingIDs.contains(receipt.id) else { throw Failure.unconfirmed }
        if let previous, previous.id != id {
            center.removeDeliveredNotifications(withIdentifiers: [previous.notificationID])
        }
        return receipt
    }

    func cancel(_ reminder: CalendarReminder) async throws {
        guard !busy else { throw Failure.busy }
        busy = true
        defer { busy = false }
        await reconcile()
        guard self.reminder(for: reminder.occasion.key) == reminder else { throw Failure.unconfirmed }
        center.removePendingNotificationRequests(withIdentifiers: [reminder.notificationID])
        await reconcile()
        guard !pendingIDs.contains(reminder.id) else { throw Failure.unconfirmed }
        center.removeDeliveredNotifications(withIdentifiers: [reminder.notificationID])
        persist(saved.filter { $0.id != reminder.id })
    }

    func clear() async throws {
        guard !busy else { throw Failure.busy }
        busy = true
        defer { busy = false }
        let requests = await center.pendingNotificationRequests()
        let pending = requests.map(\.identifier).filter { $0.hasPrefix(CalendarReminder.prefix) }
        center.removePendingNotificationRequests(withIdentifiers: pending)
        let remaining = await center.pendingNotificationRequests()
        guard !remaining.contains(where: { $0.identifier.hasPrefix(CalendarReminder.prefix) }) else {
            await reconcile()
            throw Failure.unconfirmed
        }
        let delivered = await center.deliveredNotifications()
        let shown = delivered.map(\.request.identifier).filter { $0.hasPrefix(CalendarReminder.prefix) }
        center.removeDeliveredNotifications(withIdentifiers: shown)
        pendingIDs = []
        persist([])
    }
}

/// Resolve public entries on the same sources as their pages. A missing read leaves saved dates usable.
enum ReminderSources {
    static func published(_ kind: ReminderOccasion.Kind, language: String = "eng") async throws -> [ReminderOccasion] {
        switch kind {
        case .event: return try await CatalogueReader.shared.publishedEventReminders()
        case .launchReward: return try LaunchRewardGuide.load().events.compactMap(\.reminder)
        case .season: return try await CatalogueReader.shared.publishedSeasonReminders()
        case .birthday:
            let birthdays = try await NeighborGuide.shared.birthdays(language: language)
            return birthdays.reminderOccasions()
        }
    }

    static func check(_ receipts: [CalendarReminder]) async -> [UUID: ReminderOccasion] {
        var latest: [UUID: ReminderOccasion] = [:]
        for (kind, group) in Dictionary(grouping: receipts, by: { $0.occasion.key.kind }) {
            if kind == .birthday {
                // Use the original occurrence year when comparing a date that may already have passed.
                guard let table = try? await NeighborGuide.shared.birthdays() else { continue }
                for receipt in group {
                    let year = Int(receipt.occasion.publishedDay.prefix(4))
                    let sameYear = table.reminderOccasion(id: receipt.occasion.key.sourceID, occurrenceYear: year)
                    latest[receipt.id] = sameYear ?? table.reminderOccasion(id: receipt.occasion.key.sourceID)
                }
            } else {
                guard let published = try? await published(kind) else { continue }
                for receipt in group {
                    let matches = published.filter { $0.key == receipt.occasion.key }
                    if matches.count == 1 { latest[receipt.id] = matches.first }
                }
            }
        }
        return latest
    }

}
