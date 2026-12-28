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
            Text("Published date changed from \(previous.publishedLabel) to \(current.publishedLabel).")
                .font(.footnote)
            Text("Your reminder keeps its saved time until you change it.").font(.footnote)
        }
    }
}

struct CalendarReminderButton: View {
    let occasion: ReminderOccasion
    var showDateChange = true
    @ObservedObject private var reminders = CalendarReminders.device
    @State private var editing = false

    var body: some View {
        if let saved = reminders.reminder(for: occasion.key) {
            if showDateChange { ReminderDateChange(previous: saved.occasion, current: occasion) }
            if reminders.pendingIDs.contains(saved.id) { Text("Scheduled for " + saved.timeLabel).font(.footnote) }
        }
        let action = reminders.reminder(for: occasion.key) == nil ? "Remind me" : "Change reminder"
        Button(action) { editing = true }
            .accessibilityLabel(action + " · " + occasion.subject)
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
    @State private var daysText: String
    @State private var clock: Date
    @State private var error: String?

    init(occasion: ReminderOccasion, saved: CalendarReminder?) {
        self.occasion = occasion
        self.saved = saved
        _daysText = State(initialValue: String(saved?.daysBefore ?? 1))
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
                let days = Int(daysText)
                let preview = days.flatMap {
                    occasion.notificationTime(daysBefore: $0, hour: hour, minute: minute, now: context.date)
                }
                Form {
                    Section {
                        Text(occasion.subject).font(.headline)
                        Text(occasion.sourceTimingLabel)
                        if let saved { ReminderDateChange(previous: saved.occasion, current: occasion) }
                    }
                    Section("When to remind you") {
                        LabeledContent("Days before") {
                            TextField("Days before", text: $daysText)
                                .keyboardType(.numberPad).multilineTextAlignment(.trailing)
                        }
                        DatePicker("Time on this phone", selection: $clock, displayedComponents: .hourAndMinute)
                        if let preview { LabeledContent("Remind me on", value: preview.formatted()) }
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
                                    catch { self.error = error.localizedDescription }
                                }
                            }
                        }
                    }
                    Button(saved == nil ? "Set reminder" : "Save changes") {
                        guard let days else { return }
                        Task {
                            do {
                                _ = try await reminders.schedule(occasion, daysBefore: days, hour: hour, minute: minute)
                                dismiss()
                            } catch { self.error = error.localizedDescription }
                        }
                    }
                    .disabled(preview == nil)
                }
                .disabled(reminders.busy)
                .interactiveDismissDisabled(reminders.busy)
            }
            .navigationTitle("Reminder")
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
        List {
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
                    Text(saved.occasion.sourceTimingLabel)
                    if let current = dates[saved.id] {
                        ReminderDateChange(previous: saved.occasion, current: current)
                    } else if unchecked.contains(saved.id) {
                        Text("Couldn’t check the current published date.").font(.footnote)
                    }
                    if reminders.pendingIDs.contains(saved.id) {
                        LabeledContent("Scheduled for", value: saved.timeLabel)
                    } else {
                        LabeledContent(saved.time <= .now ? "Previous reminder time" : "Time saved on this phone",
                                       value: saved.timeLabel)
                        if saved.time > .now { Text("No pending notification for this reminder.").font(.footnote) }
                    }
                    NavigationLink("Open calendar page") { CalendarReminderDestination(receipt: saved) }
                    Button("Change or cancel reminder") { editing = saved }
                } header: { Text(saved.occasion.subject) }
            }
            if checking { ProgressView("Checking published dates…") }
        }
        .navigationTitle("Reminders")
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
            Text(occasion.subject).font(.headline)
            Text(occasion.sourceTimingLabel)
            if let current {
                ReminderDateChange(previous: occasion, current: current)
            }
            CalendarReminderButton(occasion: current ?? occasion, showDateChange: false)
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

    var body: some View {
        List {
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
                        Text(birthday.sourceTimingLabel)
                        CalendarReminderButton(occasion: birthday)
                    } header: { Text(birthday.title) }
                }
            }
            if let failure {
                Text(failure)
                Button("Try again") { attempt += 1 }
            } else if birthdays == nil {
                ProgressView("Reading birthdays…")
            }
        }
        .navigationTitle("Resident birthdays")
        .searchable(text: $query, prompt: "Resident name")
        .task(id: [gameNames.code, String(attempt)]) {
            failure = nil
            do {
                let found = try await ReminderSources.published(.birthday, language: gameNames.code)
                try Task.checkCancellation()
                birthdays = found
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }
}
