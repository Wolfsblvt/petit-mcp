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
        func add(_ title: String, value: String? = nil, details: [String] = []) {
            steps.append(Row(title, step: steps.count + 1, value: value, details: details.map { Detail($0) }))
        }
        for lead in extras.lead {
            let lines = paragraphLines(lead)
            add(lines.first ?? lead, details: Array(lines.dropFirst()))
        }
        for step in agenda.personalSteps {
            add(step.title, value: step.minutes > 0 ? "\(step.minutes) min" : nil, details: ["You added this step"])
        }
        for move in advice.scheduled {
            add(names.goal(move.goal), value: move.goal.minutes.map { "\($0) min" },
                details: ["Your priority \(move.goal.priority) of 5"] + paragraphLines(move.details))
        }
        if let collection {
            add("Open \(collection.category.capitalized) in your Omnidex", value: "Time unknown",
                details: ["\(collection.collected) of \(collection.total) discoveries"])
        }

        var also = advice.followUps.filter { $0 != advice.collectionLine }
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
        var summary: [String] = []
        if figure != nil, advice.scheduled.contains(where: { $0.goal.minutes == nil }) {
            summary.append("Some steps have no time estimate.")
        }
        if extras.samplePrices { summary.append("Sample prices at the time of the reading.") }

        let notes = also.map { note -> Row in
            let lines = paragraphLines(note)
            return Row(lines.first ?? note, details: lines.dropFirst().map { Detail($0) })
        }
        return AnswerCard(
            kind: .visitPlan, eyebrow: "This visit", headline: headline, figure: figure, summary: summary,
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
