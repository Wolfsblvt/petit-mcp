import PlanetCore
import SwiftUI
import UIKit

struct ReminderSettingsLink: View {
    var body: some View {
        if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
            Link("Open notification settings", destination: url)
        }
    }
}

/// Show the old and new public dates without silently moving the local notification.
struct ReminderDateChange: View {
    let previous: ReminderOccasion
    let current: ReminderOccasion

    var body: some View {
        if current.dateChanged(from: previous) {
            Text("Published date changed from \(previous.playerPublishedLabel) to \(current.playerPublishedLabel).")
                .font(.footnote)
            Text("Your reminder keeps its saved time until you change it.").font(.footnote)
        }
    }
}

struct CalendarReminderButton: View {
    let occasion: ReminderOccasion
    @ObservedObject private var reminders = CalendarReminders.device
    @State private var editing = false

    var body: some View {
        if let saved = reminders.reminder(for: occasion.key) {
            ReminderDateChange(previous: saved.occasion, current: occasion)
            if reminders.pendingIDs.contains(saved.id) { Text("Scheduled for \(saved.timeLabel)").font(.footnote) }
        }
        let action = reminders.reminder(for: occasion.key) == nil ? String(localized: "Remind me")
                                                                 : String(localized: "Change reminder")
        Button(action) { editing = true }
            .accessibilityLabel("\(action) · \(occasion.playerSubject)")
            .sheet(isPresented: $editing) {
                CalendarReminderEditor(occasion: occasion, saved: reminders.reminder(for: occasion.key))
            }
    }
}

private struct CalendarReminderEditor: View {
    let occasion: ReminderOccasion
    let saved: CalendarReminder?
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var reminders = CalendarReminders.device
    @State private var days: Int
    @State private var clock: Date
    @State private var error: String?

    init(occasion: ReminderOccasion, saved: CalendarReminder?) {
        self.occasion = occasion
        self.saved = saved
        _days = State(initialValue: saved?.daysBefore ?? 1)
        let calendar = Calendar.current
        _clock = State(initialValue: calendar.date(bySettingHour: saved?.hour ?? 9, minute: saved?.minute ?? 0,
                                                    second: 0, of: .now) ?? .now)
    }

    var body: some View {
        NavigationStack {
            TimelineView(.everyMinute) { context in
                let time = Calendar.current.dateComponents([.hour, .minute], from: clock)
                let hour = time.hour ?? 9
                let minute = time.minute ?? 0
                let preview = occasion.notificationTime(daysBefore: days, hour: hour, minute: minute, now: context.date)
                Form {
                    Section {
                        Text(occasion.playerSubject).font(.headline)
                        Text(occasion.playerTimingLabel)
                        if let saved { ReminderDateChange(previous: saved.occasion, current: occasion) }
                    }
                    Section("When to remind you") {
                        Stepper(value: $days, in: 0...max(365, saved?.daysBefore ?? 0)) {
                            if days == 0 { Text("On the day") }
                            else { Text("\(days) days before") }
                        }
                            .accessibilityIdentifier("reminder-days")
                        DatePicker("Time on this phone", selection: $clock, displayedComponents: .hourAndMinute)
                        if let preview {
                            LabeledContent("Remind me on", value: preview.formatted(
                                Date.FormatStyle(date: .numeric, time: .shortened).locale(PlayerLanguage.locale)))
                        }
                        else { Text("That time has passed or doesn’t fit this date. Choose another time.") }
                    }
                    if let error {
                        Text(error).font(.footnote)
                        if reminders.notificationsOff { ReminderSettingsLink() }
                    }
                    if let saved {
                        Section {
                            Button("Cancel reminder", role: .destructive) {
                                Task {
                                    do { try await reminders.cancel(saved); dismiss() }
                                    catch { self.error = PlayerError.message(error, fallback: "Couldn’t complete the reminder change. Check your reminders before trying again.") }
                                }
                            }
                        }
                    }
                    Button(saved == nil ? String(localized: "Set reminder") : String(localized: "Save changes")) {
                        Task {
                            do {
                                _ = try await reminders.schedule(occasion, daysBefore: days, hour: hour, minute: minute)
                                dismiss()
                            } catch { self.error = PlayerError.message(error, fallback: "Couldn’t complete the reminder change. Check your reminders before trying again.") }
                        }
                    }
                    .disabled(preview == nil)
                }
                .disabled(reminders.busy)
                .interactiveDismissDisabled(reminders.busy)
            }
            .navigationTitle("Reminder")
            .barStays()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.disabled(reminders.busy) } }
        }
    }
}

struct CalendarRemindersView: View {
    @ObservedObject private var reminders = CalendarReminders.device
    @Environment(\.scenePhase) private var phase
    @State private var dates: [UUID: ReminderOccasion] = [:]
    @State private var unchecked: Set<UUID> = []
    @State private var checking = false
    @State private var editing: CalendarReminder?

    var body: some View {
        GuidePage(.season, title: "Reminders") {
            if reminders.notificationsOff {
                Section {
                    Text("Notifications are off on this phone.")
                    ReminderSettingsLink()
                }
            }
            if reminders.saved.isEmpty {
                Text("No saved calendar reminders. Look for Remind me on an event, season or birthday.")
            }
            ForEach(reminders.saved) { saved in
                Section {
                    Text(saved.occasion.playerTimingLabel)
                    if let current = dates[saved.id] {
                        ReminderDateChange(previous: saved.occasion, current: current)
                    } else if unchecked.contains(saved.id) {
                        Text("Couldn’t check the current published date.").font(.footnote)
                    }
                    if reminders.pendingIDs.contains(saved.id) {
                        LabeledContent("Scheduled for", value: saved.timeLabel)
                    } else {
                        LabeledContent(saved.time <= .now ? String(localized: "Previous reminder time") : String(localized: "Time saved on this phone"),
                                       value: saved.timeLabel)
                        if saved.time > .now { Text("No pending notification for this reminder.").font(.footnote) }
                    }
                    NavigationLink("Open calendar page") { CalendarReminderDestination(receipt: saved) }
                    Button("Change or cancel reminder") { editing = saved }
                } header: { GuideHeading(saved.occasion.playerSubject) }
            }
            if checking { ProgressView("Checking published dates…") }
        }
        .sheet(item: $editing, onDismiss: { Task { await refresh() } }) { saved in
            CalendarReminderEditor(occasion: dates[saved.id] ?? saved.occasion, saved: saved)
        }
        .task(id: phase) { if phase == .active { await refresh() } }
        .refreshable { await refresh() }
    }

    private func refresh() async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        await reminders.refresh()
        let checked = await ReminderSources.check(reminders.saved)
        guard !Task.isCancelled else { return }
        dates = checked
        unchecked = Set(reminders.saved.map(\.id)).subtracting(checked.keys)
    }
}

/// A notification opens the actual guide, with the saved entry as an offline fallback.
struct CalendarReminderDestination: View {
    let receipt: CalendarReminder

    var body: some View {
        switch receipt.occasion.key.kind {
        case .event: GameEventCalendarView(focusedReminder: receipt.occasion)
        case .launchReward: LaunchRewardsView(focusedReminder: receipt.occasion)
        case .season: GameCalendarView(focusedReminder: receipt.occasion)
        case .birthday: PublicBirthdaysView(focusedReminder: receipt.occasion)
        }
    }
}

struct SavedOccasionSummary: View {
    let occasion: ReminderOccasion
    @State private var current: ReminderOccasion?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(occasion.playerSubject).font(.headline)
            Text(occasion.playerTimingLabel)
            CalendarReminderButton(occasion: current ?? occasion)
        }
        .task {
            if let saved = CalendarReminders.device.reminder(for: occasion.key) {
                current = await ReminderSources.check([saved])[saved.id]
            }
        }
    }
}

/// Browse public birthdays and set reminders even without a planet or a model.
struct PublicBirthdaysView: View {
    var focusedReminder: ReminderOccasion?
    @Environment(\.gameNames) private var gameNames
    @State private var birthdays: [ReminderOccasion]?
    @State private var query = ""
    @State private var failure: String?
    @State private var attempt = 0

    init(focusedReminder: ReminderOccasion? = nil, initialName: String = "") {
        self.focusedReminder = focusedReminder
        _query = State(initialValue: initialName)
    }

    var body: some View {
        GuidePage(.season, title: "Resident birthdays") {
            if let focusedReminder {
                Section { SavedOccasionSummary(occasion: focusedReminder) }
            }
            if let birthdays {
                let matches = birthdays.filter { item in
                    item.key != focusedReminder?.key && (query.isEmpty || item.title.localizedStandardContains(query))
                }
                if matches.isEmpty, focusedReminder == nil { Text("No matching birthdays.") }
                ForEach(matches, id: \.key) { birthday in
                    Section {
                        Text(birthday.playerTimingLabel)
                        CalendarReminderButton(occasion: birthday)
                    } header: { GuideHeading(birthday.title) }
                }
            }
            if let failure {
                Text(failure)
                Button("Try again") { attempt += 1 }
            } else if birthdays == nil {
                ProgressView("Reading birthdays…")
            }
        }
        .searchable(text: $query, prompt: Text("Resident name"))
        .task(id: [gameNames.code, String(attempt)]) {
            failure = nil
            do {
                let found = try await ReminderSources.published(.birthday, language: gameNames.code)
                try Task.checkCancellation()
                birthdays = found
            } catch {
                if !Task.isCancelled { failure = PlayerError.message(error, fallback: "Couldn’t read the birthday calendar. Try again when you’re online.") }
            }
        }
    }
}
