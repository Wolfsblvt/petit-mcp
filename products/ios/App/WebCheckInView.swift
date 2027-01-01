import PlanetCore
import SwiftUI

/// The check-in sequence belongs to the web event, independently of any saved planet.
struct WebCheckInView: View {
    @State private var calendar: WebCheckIn?
    @State private var count = ""
    @State private var reward = ""
    @State private var loading = false
    @State private var failed = false
    @State private var sample = false
    @State private var showingAccount = false
    @State private var saved: WebCheckInReading?
    @State private var storageError = false
    @State private var incoming: WebCheckInReading?
    @State private var fileMessage: String?
    @State private var saving = false

    var body: some View {
        GuidePage(.season, title: "Web check-in") {
            if !sample {
                Section {
                    if let saved {
                        CheckInSummary(reading: saved)
                        if let calendar, count.isEmpty {
                            if calendar.matches(saved) {
                                Text("Estimate from the saved count").font(.subheadline)
                                Text(calendar.next(after: saved.daysClaimed, reward: reward.isEmpty ? nil : reward, language: .player))
                                    .font(.headline)
                            } else {
                                Text("Check the month before using this count. Read the rewards again or enter a count below.")
                            }
                        }
                    }
                    Button("Check my HoYoLAB status") { showingAccount = true }
                        .disabled(loading || incoming != nil || saving)
                    if storageError { Text("Couldn’t open the saved check-in. Try saving a new reading or forget this one.") }
                    if saved != nil || storageError {
                        Button("Forget saved check-in", role: .destructive) {
                            saving = true
                            Task {
                                defer { saving = false }
                                do {
                                    try await WebCheckInJournal.device.clear()
                                    saved = nil
                                    storageError = false
                                } catch { storageError = true }
                            }
                        }.disabled(incoming != nil || saving)
                    }
                } header: { GuideHeading("Last saved web check-in") } footer: {
                    Text("Status belongs to the HoYoLAB account you used. This does not claim a reward.")
                }
                Section {
                    if let incoming {
                        CheckInSummary(reading: incoming)
                        if let saved, incoming.observedAt < saved.observedAt {
                            Text("The file is older than your saved reading.").bold()
                        } else if let saved, incoming.observedAt == saved.observedAt,
                                  incoming.daysClaimed != saved.daysClaimed || incoming.checkedIn != saved.checkedIn {
                            Text("These readings disagree at the same time. Check which account the file came from.").bold()
                        }
                        Text("Only the check-in will be saved. It has no account or planet ID. Device-plan chat can use it.")
                        Button(saved == nil && !storageError ? String(localized: "Save imported check-in") : String(localized: "Replace saved check-in")) {
                            saving = true
                            Task {
                                defer { saving = false }
                                do {
                                    try await WebCheckInJournal.device.save(incoming)
                                    accept(incoming)
                                    self.incoming = nil
                                } catch { fileMessage = String(localized: "Couldn’t save. Your preview is still here.") }
                            }
                        }
                        Button("Cancel import", role: .cancel) { self.incoming = nil; fileMessage = nil }
                    } else {
                        JournalImportButton(title: String(localized: "Import web check-in"), select: preview, fileKind: .readings)
                    }
                    if let fileMessage { Text(fileMessage) }
                } header: {
                    if incoming != nil { GuideHeading("Review the file") }
                }
                .disabled(loading || saving)
            }
            Section {
                Button(loading ? String(localized: "Reading rewards…") : String(localized: "Read this month’s rewards")) {
                    loading = true
                }
                Button(sample ? String(localized: "Back to my web check-in") : String(localized: "Explore sample rewards")) {
                    sample.toggle()
                    calendar = sample ? .sample : nil
                    failed = false
                    count = ""
                    reward = ""
                }
                if failed { Text("Couldn’t load the public calendar. Try again or check HoYoLAB directly.") }
            } footer: {
                Text("The calendar uses HoYoLAB’s public reward list. It can’t check your sign-in or claim rewards. Daily tasks in the game are separate.")
            }
            .disabled(loading || incoming != nil || saving)
            if let calendar {
                Section {
                    TextField("Rewards claimed this month", text: $count)
                        .keyboardType(.numberPad)
                    Picker("Find a reward", selection: $reward) {
                        Text("Next in sequence").tag("")
                        ForEach(calendar.rewardNames, id: \.self) { name in Text(name).tag(name) }
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("web-reward")
                    if !count.isEmpty || (!reward.isEmpty && (sample || saved.map { !calendar.matches($0) } ?? true)) {
                        Text(calendar.next(after: count.isEmpty ? nil : (Int(count) ?? -1),
                                           reward: reward.isEmpty ? nil : reward, language: .player))
                            .font(.headline)
                    }
                } header: {
                    GuideHeading(sample ? String(localized: "Sample rewards") : String(localized: "\(calendar.monthName(language: .player)) rewards"))
                } footer: {
                    Text("Enter a count to try it instead of the saved count. Your entry stays on this screen.")
                }
                GuideSection("In claim order") {
                    ForEach(calendar.rewardLines(language: .player), id: \.self) { Text($0) }
                    if !sample { Text("Read \(calendar.observedAt.formatted())").font(.footnote) }
                }
            }
            Link("Open official web check-in", destination: WebCheckIn.page)
        }
        .scrollDismissesKeyboard(.immediately)
        .task {
            do { saved = try await WebCheckInJournal.device.read() }
            catch { storageError = true }
        }
        .sheet(isPresented: $showingAccount) {
            AccountCheckInSheet { reading in
                accept(reading)
                loading = true
            }
        }
        .task(id: loading) {
            guard loading else { return }
            defer { loading = false }
            failed = false
            do {
                let latest = try await WebCheckIn.load()
                try Task.checkCancellation()
                if sample || calendar?.month != latest.month {
                    count = ""
                    reward = ""
                } else if !latest.rewardNames.contains(reward) {
                    reward = ""
                }
                sample = false
                calendar = latest
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }

    private func accept(_ reading: WebCheckInReading) {
        saved = reading
        storageError = false
        count = ""
        if calendar?.matches(reading) != true { calendar = nil }
        reward = ""
        failed = false
        fileMessage = nil
    }

    private func preview(_ result: Result<URL, Error>) {
        saving = true
        fileMessage = nil
        Task {
            defer { saving = false }
            do {
                let url = try result.get()
                let reading = try await WebCheckInJournal.device.previewImport(url)
                try Task.checkCancellation()
                incoming = reading
            } catch {
                if (error as NSError).code != NSUserCancelledError {
                    fileMessage = String(localized: "Choose a full readings export with a dated web check-in. Single-planet files leave it out.")
                }
            }
        }
    }
}

private struct CheckInSummary: View {
    let reading: WebCheckInReading

    var body: some View {
        Text(reading.checkedIn ? String(localized: "Checked in at this reading") : String(localized: "Not checked in at this reading")).font(.headline)
        LabeledContent("Rewards claimed", value: String(reading.daysClaimed))
        LabeledContent("Observed", value: reading.observedAt.formatted())
        if reading.fromFile { Text("Imported from Files").font(.footnote) }
    }
}

private struct AccountCheckInSheet: View {
    let saved: (WebCheckInReading) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var browser = PlanetCardBrowser.reviewBrowser()
    @State private var permission: (@Sendable () -> Bool)?
    @State private var preview: WebCheckInReading?
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading) {
                if let preview {
                    List {
                        CheckInSummary(reading: preview)
                        Text("Saving replaces the previous account reading on this device and makes it available to device-plan chat. No planet ID is attached. Clearing website sign-ins removes this reading.")
                        Button("Save and check next reward") {
                            busy = true
                            Task {
                                defer { busy = false }
                                do {
                                    guard let permission else { throw CancellationError() }
                                    try await WebCheckInJournal.device.save(preview, allowed: permission)
                                    saved(preview)
                                    dismiss()
                                } catch { message = String(localized: "Couldn’t save. Your reading is still here.") }
                            }
                        }
                        Button("Back to HoYoLAB") { self.preview = nil }
                    }
                } else {
                    Text("Sign in on the Planet Card page. Review reads only your web check-in status and claimed count.")
                        .font(.footnote).padding(.horizontal)
                    Text(browser.host).font(.footnote).padding(.horizontal)
                    ProviderPage(browser: browser)
                    if let notice = browser.notice { Text(notice).font(.footnote).padding(.horizontal) }
                    HStack {
                        Button("Reopen card") { if let permission { browser.reopenReviewCard(allowed: permission) } }
                        Spacer()
                        Button(busy ? String(localized: "Reading…") : String(localized: "Review check-in")) {
                            busy = true
                            Task {
                                defer { busy = false }
                                do {
                                    guard let permission else { throw CancellationError() }
                                    preview = try await browser.readCheckIn(allowed: { permission() })
                                }
                                catch WebCheckInReading.Failure.signIn { message = String(localized: "Sign in to HoYoLAB on the card page first.") }
                                catch { message = String(localized: "Couldn’t read this account. Wait for the card to load or check the official web event.") }
                            }
                        }.buttonStyle(.borderedProminent)
                    }.padding(.horizontal)
                }
            }
            .disabled(busy)
            .navigationTitle("Review web check-in").navigationBarTitleDisplayMode(.inline)
            .barStays()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.disabled(busy && preview != nil) } }
            .interactiveDismissDisabled(busy && preview != nil)
            .alert("Web check-in", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK") { message = nil }
            } message: { Text(message ?? "") }
        }
        .onAppear { if permission == nil { permission = browser.reviewAllowed() } }
        .onDisappear { if let permission { browser.finishReview(allowed: permission) } }
    }
}
