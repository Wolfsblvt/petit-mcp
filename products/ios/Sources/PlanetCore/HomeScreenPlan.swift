import Foundation

/// The few plan details the Home Screen may show. The app writes them, and the widget only reads this copy.
public struct HomeScreenPlan: Codable, Equatable, Sendable {
    public struct Step: Codable, Equatable, Sendable {
        public let title: String
        public let minutes: Int?

        public init(title: String, minutes: Int?) {
            self.title = title
            self.minutes = minutes
        }
    }

    public static let stepLimit = 3
    private static let day: TimeInterval = 86_400

    public let planetName: String?
    public let steps: [Step]
    /// Tells a finished plan apart from open goals that need more time than the player usually has.
    public let hasOpenGoals: Bool
    public let savedAt: Date
    /// One daily reset for the server the player chose. Without that choice there is no countdown.
    private let reset: Date?

    public init(planetName: String?, steps: [Step], hasOpenGoals: Bool, savedAt: Date, reset: Date?) {
        self.planetName = planetName
        self.steps = Array(steps.prefix(Self.stepLimit))
        self.hasOpenGoals = hasOpenGoals
        self.savedAt = savedAt
        self.reset = reset
    }

    public func isFromToday(at date: Date, calendar: Calendar = .current) -> Bool {
        calendar.isDate(savedAt, inSameDayAs: date)
    }

    /// The published servers keep a fixed offset, so the reset repeats every 24 hours.
    public func nextReset(after date: Date) -> Date? {
        reset.map { $0.addingTimeInterval((floor(date.timeIntervalSince($0) / Self.day) + 1) * Self.day) }
    }

    /// Moments in the coming day when the displayed text changes without the app running.
    public func changes(after date: Date, calendar: Calendar = .current) -> [Date] {
        let midnight = calendar.dateInterval(of: .day, for: date)?.end
        return [midnight, nextReset(after: date)].compactMap { $0 }.sorted()
    }
}

/// One small file in the container shared by the app and its widget.
public struct HomeScreenPlanFile: Sendable {
    private let file: URL

    public static var device: Self? {
        #if targetEnvironment(simulator)
        if let value = ProcessInfo.processInfo.environment["JOURNAL_TEST_PLAY_PLAN"], let journey = UUID(uuidString: value) {
            return Self(directory: FileManager.default.temporaryDirectory.appendingPathComponent("PlanetJournalUITests", isDirectory: true)
                .appendingPathComponent(journey.uuidString, isDirectory: true))
        }
        #endif
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.wolfsblvt.petitplanet.journal")
            .map { Self(directory: $0.appendingPathComponent("HomeScreen", isDirectory: true)) }
    }

    init(directory: URL) { file = directory.appendingPathComponent("home-screen-plan.json") }

    public func read() throws -> HomeScreenPlan? {
        do { return try JSONDecoder().decode(HomeScreenPlan.self, from: Data(contentsOf: file)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    public func write(_ plan: HomeScreenPlan) throws {
        var folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #if os(iOS)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        // Widgets also refresh while the phone is locked.
        let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        let options: Data.WritingOptions = .atomic
        #endif
        try JSONEncoder().encode(plan).write(to: file, options: options)
    }

    public func remove() throws {
        do { try FileManager.default.removeItem(at: file) }
        catch let error as CocoaError where error.code == .fileNoSuchFile { }
    }
}
