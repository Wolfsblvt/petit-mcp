import Foundation
import PlanetCore

extension AnswerCard {
    /// What the plan operation adds around the scheduled goals, filed for the card as it is written for the words.
    struct VisitExtras {
        /// Comes before every goal: a watched price that is about to change, or the reward the player put first.
        var lead: [String] = []
        var notes: [String] = []
        var cautions: [String] = []
        var samplePrices = false
        /// Set only when the plan quotes prices.
        var pricesChange: Date?

        mutating func note(_ line: String, in moves: inout [String]) {
            moves.append(line)
            notes.append(line)
        }

        mutating func caution(_ line: String, in moves: inout [String]) {
            moves.append(line)
            cautions.append(line)
        }
    }

    /// This visit's steps and times, from the same agenda and advice as the words.
    static func visitPlan(_ advice: LocalPlanetSession.VisitAdvice, agenda: PlayAgenda, budget: Int?,
                          collection: CollectionVisit?, extras: VisitExtras, names: GameNames) -> AnswerCard {
        var steps: [Row] = []
        // Each step's minutes, beside its row. A step without them stays nil and is never given a share of the bar.
        var minutes: [Int?] = []
        func add(_ title: String, minutes known: Int? = nil, value: String? = nil, details: [String] = []) {
            steps.append(Row(title, step: steps.count + 1, value: known.map { "\($0) min" } ?? value,
                             details: details.map { Detail($0) }))
            minutes.append(known)
        }
        for lead in extras.lead {
            let lines = paragraphLines(lead)
            add(lines.first ?? lead, details: Array(lines.dropFirst()))
        }
        for step in agenda.personalSteps {
            add(step.title, minutes: step.minutes > 0 ? step.minutes : nil, details: ["You added this step"])
        }
        for move in advice.scheduled {
            add(names.goal(move.goal), minutes: move.goal.minutes, value: "Time unknown",
                details: ["Your priority \(move.goal.priority) of 5"] + paragraphLines(move.details))
        }
        if let collection {
            add("Open \(collection.category.capitalized) in your Omnidex", value: "Time unknown",
                details: ["\(collection.collected) of \(collection.total) discoveries"])
        }

        // The picture states the balance beside its bar. Repeating it below would say "0 min left" of a plan that runs over.
        let pictured = budget == nil || steps.isEmpty ? nil : advice.remainingLine
        var also = advice.followUps.filter { $0 != advice.collectionLine && $0 != pictured }
        let headline: String
        if let first = steps.first {
            headline = extras.lead.isEmpty ? "First: " + first.title : first.title
        } else if let first = also.first {
            // With nothing to schedule, the advice itself is the answer.
            headline = first
            also.removeFirst()
        } else {
            headline = "Nothing is scheduled for this visit."
        }
        also += extras.notes

        let planned = agenda.personalMinutes + advice.scheduled.compactMap { $0.goal.minutes }.reduce(0, +)
        var figure: String?
        if let budget { figure = "\(planned) of \(budget) min" }
        else if planned > 0 { figure = "\(planned) min planned" }
        // How many steps have no time is the picture's to say, in words as well as on the rail.
        let summary = extras.samplePrices ? ["Sample prices at the time of the reading."] : []

        let notes = also.map { note -> Row in
            let lines = paragraphLines(note)
            return Row(lines.first ?? note, details: lines.dropFirst().map { Detail($0) })
        }
        return AnswerCard(
            kind: .visitPlan, eyebrow: "This visit", headline: headline, figure: figure,
            picture: steps.isEmpty ? nil : Picture.minutes(Minutes(available: budget, steps: minutes)), summary: summary,
            sections: [.init("Steps", rows: steps), .init("Also", rows: notes)],
            cautions: extras.cautions,
            evidence: collection.map { [Evidence("Collections · " + $0.source, $0.observedAt)] } ?? [],
            expires: extras.pricesChange.map { Expiry("Prices change", $0) },
            actions: [.openPlan])
    }

    private static func paragraphLines(_ text: String) -> [String] {
        text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}
