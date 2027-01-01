import SwiftUI
import PlanetCore

/// Review one local source at a time. An imported planet and a viewed card can share the same UID.
struct SavedDataView: View {
    let files: DeviceJournal
    let cards: DeviceJournal
    @Binding var imported: [PlanetReading.Role]
    @Binding var viewed: [PlanetReading.Role]
    @Environment(\.dismiss) private var dismiss
    @State private var review: Review?
    @State private var busy = false
    @State private var message: String?

    private struct Review {
        let journal: DeviceJournal?
        let scope: PlayGoalScope
        let readings: [PlanetReading]
        let plan: PlayGoals
        let pages: [MemoryPage]
        let drafts: [MemoryPage]
        let hasKeepsake: Bool
        let title: String

        var details: String {
            let stacks = plan.cropBag.count + plan.ingredientBag.count
            let counts = String(localized: "\(plan.goals.count) goals, \(plan.checklist?.entries.count ?? 0) tasks, \(stacks) counted stacks, \(plan.visits.count) visit reports and \(plan.collectionNotes.count) collection notes")
            if scope.role != nil {
                let pictures = Set((pages + drafts).flatMap(\.pictures)).count
                let diary = pages.isEmpty && drafts.isEmpty ? "" : String(localized: " This also deletes \(pages.count) journal pages, \(drafts.count) drafts and \(pictures) pictures, including private pages. Plan and readings exports don’t include them.")
                let keepsake = hasKeepsake ? String(localized: " This also deletes this journal’s keepsake draft.") : ""
                return String(localized: "Delete \(readings.count) readings including rosters and this planet’s plan with \(counts) and preferences?") + diary + keepsake
                    + String(localized: " Other planets, the device plan and exports stay.")
            }
            return String(localized: "Clear \(counts), \(plan.watches.count) price watches, device preferences and event, season and birthday reminders? Personal journal pages, saved planets, shop displays, the shop reminder and exports stay.")
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if let message { Text(message).accessibilityIdentifier("local-data-result") }
                Section {
                    Text("Choose a journal to review before deleting. To keep a copy, open Transfer play plan first. Export the plan and the planet’s readings as separate files.")
                    Text("This leaves your game account, website sign-ins and files you exported alone.")
                }
                planets(viewed, in: cards, title: String(localized: "Planet Cards"))
                planets(imported, in: files, title: String(localized: "Imported planets"))
                Section {
                    Button("My device plan") { prepare(title: String(localized: "My device plan")) }
                } footer: {
                    Text("Manage shop history separately in Home crop bids.")
                }
            }
            .navigationTitle("Saved data")
            .barStays()
            .toolbar {
                ScreenshotButton(planets: viewed.map { .init(origin: .planetCard, role: $0) }
                    + imported.map { .init(origin: .files, role: $0) }, files: files, cards: cards)
                Button("Done") { dismiss() }
            }
            .disabled(busy)
            .interactiveDismissDisabled(busy)
            .alert(review?.title ?? String(localized: "Saved data"), isPresented: Binding(
                get: { review != nil }, set: { if !$0 { review = nil } }
            ), presenting: review) { item in
                let action = item.scope.role == nil ? String(localized: "Clear device plan") : String(localized: "Delete this planet")
                Button(action, role: .destructive) {
                    remove(item)
                }
                Button("Cancel", role: .cancel) {}
            } message: { item in
                Text(item.details + String(localized: " This can’t be undone."))
            }
        }
    }

    @ViewBuilder private func planets(_ roles: [PlanetReading.Role], in journal: DeviceJournal, title: String) -> some View {
        if !roles.isEmpty {
            Section(title) {
                ForEach(roles, id: \.self) { role in
                    let name = String(localized: "Planet \(role.uid) · \(role.serverTitle)")
                    Button(name) { prepare(title: "\(title) · \(name)", planet: (journal, role)) }
                }
            }
        }
    }

    private func prepare(title: String, planet: (DeviceJournal, PlanetReading.Role)? = nil) {
        busy = true
        message = nil
        Task {
            defer { busy = false }
            do {
                var scope = PlayGoalScope.personal
                var readings: [PlanetReading] = []
                if let (journal, role) = planet {
                    scope = PlayGoalScope(journalID: try await journal.journalID(), role: role)
                    readings = try await journal.readings(for: role)
                }
                let plan = try await PlayGoalJournal.device.read(scope)
                let pages: [MemoryPage] = scope.role == nil ? [] : try await MemoryBook.device.pages(in: scope)
                let drafts: [MemoryPage] = scope.role == nil ? [] : try await MemoryBook.device.drafts(in: scope)
                let hasKeepsake = if scope.role != nil { try await MemoryBook.device.keepsake(in: scope) != nil } else { false }
                review = Review(journal: planet?.0, scope: scope, readings: readings, plan: plan, pages: pages, drafts: drafts,
                                hasKeepsake: hasKeepsake, title: title)
            } catch { message = String(localized: "Couldn’t open the saved data for review. Try again.") }
        }
    }

    private func remove(_ item: Review) {
        busy = true
        Task {
            defer { busy = false }
            // Clear the plan first. If its file cannot be saved, keep the planet row that opens it.
            do { try await PlayGoalJournal.device.clear(item.scope, matching: item.plan) }
            catch { message = String(localized: "Couldn’t clear this plan. Review the current data and try again."); return }
            if let journal = item.journal, let role = item.scope.role {
                do { try await MemoryBook.device.clear(item.scope, matching: item.pages, drafts: item.drafts) }
                catch {
                    message = String(localized: "Plan cleared. Journal pages and readings remain. Review the current pages and try again.")
                    return
                }
                do { try await journal.removeReadings(for: role, matching: item.readings) }
                catch {
                    message = String(localized: "Plan and journal pages cleared. The readings remain. Review this planet again before deleting it.")
                    return
                }
                if journal === files { imported.removeAll { $0 == role } }
                else { viewed.removeAll { $0 == role } }
            }
            if item.scope.role == nil {
                do { try await CalendarReminders.device.clear() }
                catch {
                    message = String(localized: "Device plan cleared. Couldn’t confirm that calendar reminders cleared. Try again.")
                    return
                }
            }
            message = String(localized: "Removed from this device · \(item.title)")
        }
    }
}
