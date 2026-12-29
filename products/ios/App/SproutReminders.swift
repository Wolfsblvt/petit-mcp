import PlanetCore
import SwiftUI

/// Resolve a typed request on the phone and confirm only what iOS has on file.
@MainActor
enum SproutReminders {
    static func answer(_ request: ReminderRequest, language: String = "eng") async -> String {
        let reminders = CalendarReminders.device
        await reminders.refresh()
        do {
            switch request {
            case .help:
                if PlayerLanguage.locale.language.languageCode?.identifier == "de" {
                    return String(localized: "Ask me which reminders you have. You can set or cancel a reminder in Reminders.")
                }
                return "Try “Remind me three days before the Lantern Walk ends at 6 pm”, “List my reminders” or “Cancel my reminder for Lantern Walk”. If you leave out the time, I’ll use 9 am on this phone."
            case .list:
                guard !reminders.saved.isEmpty else { return String(localized: "You don’t have any saved calendar reminders.") }
                let dates = await ReminderSources.check(reminders.saved)
                return reminders.saved.map { saved in
                    let status = reminders.pendingIDs.contains(saved.id) ? String(localized: "scheduled") :
                        (saved.time <= .now ? String(localized: "previous reminder") : String(localized: "no pending notification"))
                    let time = saved.time.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(PlayerLanguage.locale))
                    let subject = playerSubject(saved.occasion)
                    var line = String(localized: "\(subject) · \(time) (\(status))")
                    if let current = dates[saved.id], current.dateChanged(from: saved.occasion) {
                        line += "\n" + String(localized: "Published date moved from \(saved.occasion.publishedLabel) to \(current.publishedLabel). The saved time hasn’t moved.")
                    } else if dates[saved.id] == nil {
                        line += "\n" + String(localized: "I couldn’t check the current published date.")
                    }
                    return line
                }.joined(separator: "\n\n")
            case .cancel(let target):
                let matches = ReminderOccasion.matching(target, in: reminders.saved.map(\.occasion))
                guard matches.count == 1, let match = matches.first,
                      let saved = reminders.reminder(for: match.key) else {
                    return matches.isEmpty ? "I couldn’t match a saved reminder. Ask me to list your reminders." :
                        "Which reminder? " + choicesText(matches) + "."
                }
                try await reminders.cancel(saved)
                return "I canceled the reminder for \(saved.occasion.subject)."
            case .schedule(let target, let kind, let days, let hour, let minute):
                let choices: [ReminderOccasion]
                if let kind {
                    choices = try await ReminderSources.published(kind, language: language)
                } else {
                    let rewards = (try? await ReminderSources.published(.launchReward)) ?? []
                    do {
                        choices = try await ReminderSources.published(.event) + rewards
                    } catch {
                        guard !ReminderOccasion.matching(target, in: rewards).isEmpty else { throw error }
                        choices = rewards
                    }
                }
                let today = ReminderOccasion.dayText(.now)
                let upcoming = choices.filter { $0.publishedDay >= today }
                let matches: [ReminderOccasion]
                if kind == .season {
                    let running = CatalogueReader.GameCalendar.seasonsCoveringDay(in: upcoming)
                    matches = ["current", "running", "season"].contains(target) ? running :
                        ReminderOccasion.matching(target, in: running)
                } else {
                    let named = ReminderOccasion.matching(target, in: upcoming)
                    matches = named.isEmpty && target.hasSuffix(" event")
                        ? ReminderOccasion.matching(String(target.dropLast(" event".count)), in: upcoming) : named
                }
                guard matches.count == 1, let occasion = matches.first else {
                    return matches.isEmpty ? "I couldn’t find a matching published date. Check the name in the calendar and try again." :
                        "Which one did you mean? " + choicesText(matches) + "."
                }
                let previous = reminders.reminder(for: occasion.key)?.occasion
                let saved = try await reminders.schedule(occasion, daysBefore: days, hour: hour, minute: minute)
                let receipt = "I’ll remind you about \(occasion.subject) on \(saved.timeLabel)."
                if let previous, occasion.dateChanged(from: previous) {
                    return receipt + "\nThe published date moved from \(previous.publishedLabel) to \(occasion.publishedLabel)."
                }
                return receipt + "\n" + occasion.sourceTimingLabel + "."
            }
        } catch {
            return error.localizedDescription
        }
    }

    private static func playerSubject(_ occasion: ReminderOccasion) -> String {
        switch occasion.key.kind {
        case .birthday: String(localized: "\(occasion.title)’s birthday")
        case .season: String(localized: "\(occasion.title) season")
        case .event, .launchReward: occasion.title
        }
    }

    private static func choicesText(_ choices: [ReminderOccasion]) -> String {
        choices.map { $0.subject + " on " + $0.publishedDay }.joined(separator: ", ")
    }
}

/// Keep explicit Sprout reminder requests usable on phones without a model.
struct AskSproutRemindersView: View {
    @Environment(\.gameNames) private var gameNames
    @ObservedObject private var reminders = CalendarReminders.device
    @State private var draft = ""
    @State private var reply: String?
    @State private var asking = false

    var body: some View {
        Form {
            Section {
                TextField("Ask about a reminder", text: $draft, axis: .vertical)
                Button("Ask Sprout", action: ask).disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } footer: {
                if PlayerLanguage.locale.language.languageCode?.identifier == "de" {
                    Text("Try asking which reminders you have. The request stays on this phone.")
                } else {
                    Text("Try “Remind me three days before the Lantern Walk ends” or “List my reminders”. The request stays on this phone.")
                }
            }
            .disabled(asking)
            if let reply {
                Section("Sprout") {
                    Text(reply)
                    if reminders.notificationsOff { ReminderSettingsLink() }
                }
            }
            NavigationLink("Open Reminders") { CalendarRemindersView() }
        }
        .navigationTitle("Ask Sprout about reminders")
    }

    private func ask() {
        let request = ReminderRequest(draft, playerLanguage: PlayerLanguage.identifier) ?? .help
        asking = true
        Task {
            defer { asking = false }
            reply = await SproutReminders.answer(request, language: gameNames.code)
        }
    }
}
