import Foundation

extension ScreenshotText {
    /// Vision rectangles use a bottom-left origin. Leave the suggested text editable.
    static func reference(lines: [String], boxes: [CGRect]) -> String? {
        guard boxes.count == lines.count else { return nil }
        let rows = zip(lines, boxes).map { ReferenceLine(text: $0.0, box: $0.1) }
            .filter { !$0.key.isEmpty && !$0.key.hasPrefix("uid") }
            .sorted { $0.box.midY > $1.box.midY }
        if let checklist = rows.first(where: { $0.key == "setup checklist" }) {
            return setupNote(rows, heading: checklist)
        }
        let isTracked = rows.contains { $0.key == "stop tracking" }
        let hasStory = rows.contains { $0.key == "story" }
        guard isTracked || hasStory else { return overlayNote(rows) }
        guard let area = rows.first(where: { $0.key == "current area" }) else { return nil }
        let panel = rows.filter { area.aligned($0) }
        let objectives = panel.drop(while: { $0.box.midY >= area.box.minY })
        guard let title = panel.last(where: { $0.box.midY > area.box.maxY }),
              let step = objectives.first,
              !step.isTrackingControl, area.box.midY - step.box.midY < 5 * area.box.height else { return nil }
        var note = [(isTracked ? "Tracked quest · " : "Quest · ") + title.text,
                    wrappedObjective(step, continuingWith: objectives.dropFirst())]
        if let timer = panel.first(where: { $0.key.hasPrefix("time remaining") }) {
            note.append("At capture · " + timer.text)
        }
        return note.joined(separator: "\n")
    }

    /// The same tracked objective can appear over a photo. Keep the scene as the primary subject.
    private static func overlayNote(_ rows: [ReferenceLine]) -> String? {
        let shortcuts = Set(rows.filter { $0.box.midY > 0.84 && $0.box.midX > 0.5 }.flatMap {
            $0.key.replacingOccurrences(of: "planetmakerbackpack", with: "planetmaker backpack")
                .split { !$0.isLetter }
        })
        guard shortcuts.contains("backpack"),
              !shortcuts.isDisjoint(with: ["planetmaker", "starcove", "loomix", "starsea"]) else { return nil }
        let panel = rows.filter {
            $0.box.minX < 0.13 && $0.box.midY > 0.52 && $0.box.midY < 0.82 &&
                $0.text.contains(where: \.isLetter)
        }
        guard let title = panel.first, title.box.midY > 0.68, title.box.height > 0,
              let first = panel.dropFirst().first, title.aligned(first),
              title.box.midY - first.box.midY >= title.box.height,
              title.box.midY - first.box.midY <= 3 * title.box.height else { return nil }
        return "Tracked quest · " + title.text + "\n" + wrappedObjective(first, continuingWith: panel.dropFirst(2))
    }

    private static func wrappedObjective(_ first: ReferenceLine, continuingWith rows: ArraySlice<ReferenceLine>) -> String {
        var step = [first.text]
        var previous = first
        for line in rows {
            let gap = previous.box.midY - line.box.midY
            guard gap > 0, gap <= 1.8 * first.box.height,
                  abs(first.box.minX - line.box.minX) <= first.box.height,
                  !line.isTrackingControl, line.text.contains(where: \.isLetter),
                  !line.text.trimmingCharacters(in: .whitespaces).hasPrefix("•") else { break }
            step.append(line.text)
            previous = line
        }
        return step.joined(separator: " ")
    }

    private static func setupNote(_ rows: [ReferenceLine], heading: ReferenceLine) -> String? {
        let panel = rows.filter { heading.aligned($0) }
        guard let title = panel.last(where: { $0.box.midY > heading.box.maxY }),
              let end = panel.first(where: { $0.key == "requirements" && $0.box.midY < heading.box.minY })
        else { return nil }
        let items = rows.filter { $0.box.midY < heading.box.minY && $0.box.midY > end.box.maxY }
        var list: [String] = []
        for item in items where heading.aligned(item) && !item.isMultiplier {
            if let count = ScreenshotCount.candidate(item.text), let name = ScreenshotText.name(item.text) {
                list.append("\(name) × \(count.quantity)")
                continue
            }
            guard item.text.contains(where: \.isLetter) else { continue }
            let amounts = items.filter { $0.isMultiplier && $0.box.minX > item.box.maxX &&
                abs($0.box.midY - item.box.midY) < item.box.height / 2 }
            guard amounts.count == 1, let amount = amounts.first else { continue }
            list.append(item.text + " " + amount.text)
        }
        guard !list.isEmpty else { return nil }
        var note = ["Setup checklist · " + title.text] + list
        if let size = panel.first(where: { $0.key.hasPrefix("size up to") && $0.box.midY < end.box.minY }) {
            note.append(size.text)
        }
        if rows.contains(where: { $0.key == "not set up" }) { note.append("Not set up at capture") }
        return note.joined(separator: "\n")
    }
}

private struct ReferenceLine {
    let text: String
    let box: CGRect
    var key: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters).union(.symbols)).lowercased()
    }
    var isMultiplier: Bool {
        text.range(of: #"^[xX×]\s*\d+$"#, options: .regularExpression) != nil
    }
    var isTrackingControl: Bool { key == "track" || key == "stop tracking" }
    func aligned(_ line: Self) -> Bool {
        abs(line.box.minX - box.minX) <= 5 * box.height
    }
}
