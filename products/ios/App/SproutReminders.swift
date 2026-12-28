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
                if PlayerLanguage.locale.language.languageCode?.identifier != "en" {
                    return String(localized: "Which reminder, on what day and at what time? Try “Remind me three days before the Lantern Walk ends at 6 pm”.")
                }
                return "Try “Remind me three days before the Lantern Walk ends at 6 pm”, “List my reminders” or “Cancel my reminder for Lantern Walk”. If you leave out the time, I’ll use 9 am on this phone."
            case .list:
                guard !reminders.saved.isEmpty else { return String(localized: "You don’t have any saved calendar reminders.") }
                let dates = await ReminderSources.check(reminders.saved)
                return reminders.saved.map { saved in
                    let status = reminders.pendingIDs.contains(saved.id) ? String(localized: "scheduled") :
                        (saved.time <= .now ? String(localized: "previous reminder") : String(localized: "no pending notification"))
                    let time = saved.time.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(PlayerLanguage.locale))
                    let subject = saved.occasion.playerSubject
                    var line = String(localized: "\(subject) · \(time) (\(status))")
                    if let current = dates[saved.id], current.dateChanged(from: saved.occasion) {
                        line += "\n" + String(localized: "Published date moved from \(saved.occasion.playerPublishedLabel) to \(current.playerPublishedLabel). The saved time hasn’t moved.")
                    } else if dates[saved.id] == nil {
                        line += "\n" + String(localized: "I couldn’t check the current published date.")
                    }
                    return line
                }.joined(separator: "\n\n")
            case .cancel(let target), .cancelNamed(let target):
                let occasions = reminders.saved.map(\.occasion)
                let matches: [ReminderOccasion]
                if case .cancelNamed = request {
                    matches = await savedMatches(target, in: occasions, language: language)
                } else {
                    matches = ReminderOccasion.matching(target, in: occasions)
                }
                guard matches.count == 1, let match = matches.first,
                      let saved = reminders.reminder(for: match.key) else {
                    return missingMatch(matches, saved: true)
                }
                try await reminders.cancel(saved)
                let subject = saved.occasion.playerSubject
                let time = saved.timeLabel
                return String(localized: "I canceled the reminder for \(subject) (\(time)). You can set it again in Reminders.")
            case .scheduleOn(let target, let day, let hour, let minute, let changing):
                let matches: [ReminderOccasion]
                var names: [ReminderOccasion.Key: String] = [:]
                if changing {
                    matches = await savedMatches(target, in: reminders.saved.map(\.occasion), language: language)
                } else {
                    let events = try await namedEvents(language: language)
                    let rewards = (try? await ReminderSources.published(.launchReward)) ?? []
                    let today = ReminderOccasion.dayText(.now)
                    names = eventNames(events)
                    let upcoming = (events.map(\.occasion) + rewards).filter { $0.publishedDay >= today }
                    matches = exactMatches(target, in: upcoming, names: names)
                }
                guard matches.count == 1, let occasion = matches.first else {
                    return missingMatch(matches, saved: changing)
                }
                let previous = reminders.reminder(for: occasion.key)
                guard let offset = occasion.reminderOffset(on: day, hour: hour, minute: minute) else {
                    return String(localized: "What other day and time should I use? Choose an unambiguous future time that fits the published date.")
                }
                let saved = try await reminders.schedule(occasion, daysBefore: offset, hour: hour, minute: minute)
                return receipt(saved, replacing: previous, eventName: names[occasion.key])
            case .schedule(let target, let kind, let days, let hour, let minute):
                let choices: [ReminderOccasion]
                if let kind {
                    choices = try await ReminderSources.published(kind, language: language)
                } else {
                    choices = try await publishedEvents(matching: target)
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
                    return missingMatch(matches, saved: false)
                }
                let previous = reminders.reminder(for: occasion.key)
                let saved = try await reminders.schedule(occasion, daysBefore: days, hour: hour, minute: minute)
                return receipt(saved, replacing: previous)
            }
        } catch let failure as CalendarReminders.Failure {
            return failure.localizedDescription
        } catch {
            return String(localized: "I couldn’t confirm the reminder. Check Reminders before trying again.")
        }
    }

    private static func publishedEvents(matching target: String) async throws -> [ReminderOccasion] {
        let rewards = (try? await ReminderSources.published(.launchReward)) ?? []
        do {
            return try await ReminderSources.published(.event) + rewards
        } catch {
            guard !ReminderOccasion.matching(target, in: rewards).isEmpty else { throw error }
            return rewards
        }
    }

    private static func namedEvents(language: String) async throws -> [(occasion: ReminderOccasion, name: String)] {
        try await CatalogueReader.shared.publishedEventReminders(language: GameLanguage(rawValue: language) ?? .eng)
    }

    private static func eventNames(_ events: [(occasion: ReminderOccasion, name: String)]) -> [ReminderOccasion.Key: String] {
        Dictionary(events.map { ($0.occasion.key, $0.name) }, uniquingKeysWith: { first, _ in first })
    }

    private static func savedMatches(_ target: String, in choices: [ReminderOccasion], language: String) async -> [ReminderOccasion] {
        let direct = exactMatches(target, in: choices)
        guard direct.isEmpty, language != "eng", choices.contains(where: { $0.key.kind == .event }),
              let events = try? await namedEvents(language: language) else { return direct }
        return exactMatches(target, in: choices, names: eventNames(events))
    }

    private static func exactMatches(_ target: String, in choices: [ReminderOccasion],
                                     names: [ReminderOccasion.Key: String] = [:]) -> [ReminderOccasion] {
        let wanted = RecipeGuide.catalogueNameKey(target)
        guard !wanted.isEmpty else { return [] }
        func matching(_ key: String) -> [ReminderOccasion] {
            choices.filter { occasion in
                let labels = [occasion.title, occasion.subject, occasion.playerSubject] + [names[occasion.key]].compactMap { $0 }
                return labels.contains { name in
                    [name, name + " am " + occasion.publishedDay, name + " on " + occasion.publishedDay]
                        .contains { RecipeGuide.catalogueNameKey($0) == key }
                }
            }
        }
        let exact = matching(wanted)
        if exact.isEmpty, let bare = ReminderRequest.withoutArticle(target) {
            return matching(RecipeGuide.catalogueNameKey(bare))
        }
        return exact
    }

    private static func missingMatch(_ choices: [ReminderOccasion], saved: Bool) -> String {
        if choices.isEmpty {
            return saved
                ? String(localized: "Which saved reminder do you mean? Ask me to list your reminders.")
                : String(localized: "Which event do you mean? Use the exact name from the calendar.")
        }
        let names = choices.map { "\($0.playerSubject) · \($0.publishedDay)" }.joined(separator: "\n")
        return String(localized: "Which one did you mean? Give its name and published date (YYYY-MM-DD).") + "\n" + names
    }

    private static func receipt(_ saved: CalendarReminder, replacing previous: CalendarReminder?, eventName: String? = nil) -> String {
        let occasion = saved.occasion
        let subject = eventName ?? occasion.playerSubject
        let time = saved.timeLabel
        guard let previous else {
            return String(localized: "I’ll remind you about \(subject) on \(time). Ask me to cancel it to take it back.")
                + "\n" + occasion.playerTimingLabel
        }
        let earlier = previous.timeLabel
        let changed = String(localized: "I moved the reminder for \(subject) from \(earlier) to \(time). You can change it back in Reminders.")
        if occasion.dateChanged(from: previous.occasion) {
            return changed + String(localized: "\nThe published date moved from \(previous.occasion.playerPublishedLabel) to \(occasion.playerPublishedLabel).")
        }
        return changed + "\n" + occasion.playerTimingLabel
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
        GuideRoom {
            Section {
                TextField("Ask about a reminder", text: $draft, axis: .vertical)
                    .accessibilityLabel("Ask about a reminder")
                Button("Ask Sprout", action: ask).disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } footer: {
                if PlayerLanguage.locale.language.languageCode?.identifier == "de" {
                    Text("Try setting, changing or canceling a reminder. The request stays on this phone.")
                } else {
                    Text("Try “Remind me three days before the Lantern Walk ends” or “List my reminders”. The request stays on this phone.")
                }
            }
            .disabled(asking)
            if let reply {
                GuideSection("Sprout") {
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
