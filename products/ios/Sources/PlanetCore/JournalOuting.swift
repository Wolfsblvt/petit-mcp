import Foundation

/// A visit invitation made from player records. It never predicts a route or live game conditions.
public struct JournalOuting: Equatable, Sendable {
    public enum Mood: String, CaseIterable, Sendable {
        case unwind, discover, make, visit, wander, surprise

        public var title: String {
            switch self {
            case .unwind: "Unwind"
            case .discover: "Discover"
            case .make: "Make something"
            case .visit: "Visit somebody"
            case .wander: "Get lost"
            case .surprise: "Surprise me"
            }
        }

        public func title(copy: AdviceLanguage) -> String { copy.core(title) }
    }

    public let hint: String
    public let opening: String
    public let optionalStep: String?
    public let reason: String?
    public let pageID: UUID?
    public private(set) var sighting: CreatureGuide.Sighting? = nil
    /// When the journal last mentioned a place it has been quiet about.
    public private(set) var lastInJournal: Date? = nil

    /// Count whole days, so two evenings start with different ideas.
    public static func today(now: Date = Date(), calendar: Calendar = .current) -> Int {
        max(0, calendar.ordinality(of: .day, in: .era, for: now) ?? 0)
    }

    /// Rotate through distinct invitations for the same mood without changing the saved journal.
    /// The day chooses where to start. A remembered place or clue still comes before a general idea.
    /// With longAgo, the place the journal has been quiet about for longest comes first, whatever the day.
    public static func suggest(mood: Mood, minutes: Int, pages: [MemoryPage], plan: PlayGoals?,
                               reroll: Int = 0, day: Int = 0, longAgo: Bool = false, copy: AdviceLanguage = .tool) -> JournalOuting {
        let turn = max(0, reroll)
        let forgotten = longAgo ? longUnmentioned(pages) : []
        if !forgotten.isEmpty {
            let (page, last) = forgotten[turn % forgotten.count]
            return goBack(to: page, last: last, mood: mood, short: minutes <= 5, copy: copy)
        }
        let options: [Mood] = [.unwind, .discover, .make, .visit, .wander]
        let choice = mood == .surprise ? options[(turn % options.count + day % options.count) % options.count] : mood
        let round = mood == .surprise ? turn / options.count : turn
        let places = starting(uniquePlaces(pages), on: day)
        let clues = starting(plan?.goals.filter { goal in
            goal.isOpen && goal.identifiedCreature == nil && (goal.sighting != nil || !goal.sightingReports.isEmpty)
        } ?? [], on: day)
        let opensDay = (round % 2 + day % 2) % 2 == 0
        let short = minutes <= 5

        switch choice {
        case .unwind, .wander:
            if round % (places.count + 2) < places.count {
                let page = places[round % (places.count + 2)]
                let place = page.place ?? page.title
                return JournalOuting(hint: copy.core("There’s a place you already cared enough to remember."),
                                     opening: choice == .unwind ? copy.core("Go back to %@ and stop for a look.", place)
                                         : copy.core("Take an unfamiliar turn near %@ and stop for a look.", place),
                                     optionalStep: short ? nil : copy.core("Find a different angle. Take a picture only if you feel like keeping it."),
                                     reason: rememberedReason(page, copy: copy), pageID: page.id)
            }
            if opensDay {
                return invitation(copy.core("Follow a sound that makes you curious."),
                                  copy.core("Wander until the sound changes. See if you can find where it starts."),
                                  copy.core("Leave yourself a word or a picture so you could find the spot again."), short: short)
            }
            return invitation(copy.core("Look for the best seat with a view."),
                              copy.core("Walk to somewhere familiar and stop where you can see your favorite part of it."),
                              copy.core("See how the view changes from one step to the left."), short: short)
        case .discover:
            if round % (clues.count + 2) < clues.count {
                let goal = clues[round % (clues.count + 2)]
                let sighting = goal.sightingReports.last?.sighting ?? goal.sighting
                return JournalOuting(hint: copy.core("An old sighting could use a second look."),
                                     opening: copy.core("Look where you remember “%@”.", goal.title),
                                     optionalStep: short ? nil : copy.core("See whether anything about the spot or conditions feels different this time."),
                                     reason: sighting.map { copy.core("Your saved clue · %@", $0.clues) }, pageID: nil,
                                     sighting: sighting)
            }
            return opensDay
                ? invitation(copy.core("See what’s moving near a place you tend to pass."),
                             copy.core("Stop at the edge of water or a patch of grass and watch for movement."),
                             copy.core("Give anything unfamiliar a nickname before checking the creature guide."), short: short)
                : invitation(copy.core("Listen before you look."),
                             copy.core("Find a safe place to stop and wait for an unfamiliar sound or movement."),
                             copy.core("Write down the one clue you could recognize tomorrow."), short: short)
        case .make:
            if round % (places.count + 2) < places.count {
                let page = places[round % (places.count + 2)]
                return JournalOuting(hint: copy.core("A familiar place could be the start of something small."),
                                     opening: copy.core("Revisit %@. Imagine one small change you could make there.", page.place ?? page.title),
                                     optionalStep: short ? nil : copy.core("Try moving something you already own, or keep the idea for next time."),
                                     reason: rememberedReason(page, copy: copy), pageID: page.id)
            }
            return opensDay
                ? invitation(copy.core("Make a place somebody might want to pause."),
                             copy.core("Find a spot for a favorite object you already own. Try it from two angles."),
                             copy.core("Keep the version you’d want to pass on a walk."), short: short)
                : invitation(copy.core("Design a corner around one color."),
                             copy.core("Find one object in a color you like and try it somewhere unexpected."),
                             copy.core("Take a picture before you decide whether to move it back."), short: short)
        case .visit:
            return opensDay
                ? invitation(copy.core("Make a little time for somebody who’s around."),
                             copy.core("Say hello to a Neighbor you happen to see. Notice what they’re up to."),
                             copy.core("If they’re busy, leave the visit for later and enjoy the walk back."), short: short)
                : invitation(copy.core("Think of a place a friend might like."),
                             copy.core("Look for a spot you’d show a friend. Save the invitation for the next time you see them."),
                             copy.core("Take a picture you could send with the invitation."), short: short)
        case .surprise:
            return invitation(copy.core("Take the long way home."), copy.core("Turn down a path you usually walk past."), nil, short: short)
        }
    }

    private static func starting<Item>(_ items: [Item], on day: Int) -> [Item] {
        guard !items.isEmpty else { return items }
        let start = day % items.count
        return Array(items[start...] + items[..<start])
    }

    /// Named places the journal has been quiet about, longest first, with the date of their latest page.
    /// A journal that names no places still has old pages to go back to.
    private static func longUnmentioned(_ pages: [MemoryPage]) -> [(MemoryPage, Date)] {
        let recallable = pages.filter(\.allowsRecall)
        var latest: [String: Date] = [:]
        for page in recallable {
            guard let name = page.place?.lowercased() else { continue }
            latest[name] = max(latest[name] ?? page.date, page.date)
        }
        let found: [(MemoryPage, Date)] = latest.isEmpty
            ? recallable.filter { !$0.title.isEmpty || reasonWords($0) != nil }.map { ($0, $0.date) }
            : uniquePlaces(pages).map { page in (page, page.place.flatMap { latest[$0.lowercased()] } ?? page.date) }
        return found.sorted { $0.1 < $1.1 }
    }

    private static func goBack(to page: MemoryPage, last: Date, mood: Mood, short: Bool, copy: AdviceLanguage) -> JournalOuting {
        let named = page.title.isEmpty ? copy.core("this page") : "“\(page.title)”"
        let opening = page.place.map { copy.core("Go back to %@ and stop for a look.", $0) }
            ?? copy.core("Open %@ in your journal. If it’s about a spot on your planet, go and see it again.", named)
        let step = mood == .make ? copy.core("Imagine one small change you could make there.")
            : copy.core("See what changed since. Take a picture only if you feel like keeping it.")
        return JournalOuting(hint: copy.core("Your journal has been quiet about this one for a while."), opening: opening,
                             optionalStep: short ? nil : step, reason: rememberedReason(page, copy: copy), pageID: page.id,
                             lastInJournal: last)
    }

    private static func uniquePlaces(_ pages: [MemoryPage]) -> [MemoryPage] {
        var places: [MemoryPage] = []
        var positions: [String: Int] = [:]
        for page in pages.sorted(by: { $0.date > $1.date }) {
            guard page.allowsRecall, let name = page.place?.lowercased() else { continue }
            if let position = positions[name] {
                if reasonWords(places[position]) == nil, reasonWords(page) != nil {
                    // Keep the place in recent activity order, and link to the page that explains it.
                    places[position] = page
                }
            } else {
                positions[name] = places.count
                places.append(page)
            }
        }
        return places
    }

    private static func rememberedReason(_ page: MemoryPage, copy: AdviceLanguage) -> String {
        return copy.core("From your journal · %@", page.title.isEmpty ? (page.place ?? copy.core("Saved place")) : page.title)
            + (reasonWords(page).map { "\n" + String($0.prefix(180)) } ?? "")
    }

    private static func reasonWords(_ page: MemoryPage) -> Substring? {
        (page.correction ?? page.playerText).split(whereSeparator: \.isNewline).first
    }

    private static func invitation(_ hint: String, _ opening: String, _ optionalStep: String?, short: Bool) -> JournalOuting {
        JournalOuting(hint: hint, opening: opening, optionalStep: short ? nil : optionalStep, reason: nil, pageID: nil)
    }
}
