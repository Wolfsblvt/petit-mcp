import Foundation

extension ScreenshotText {
    /// Vision rectangles use a bottom-left origin. Read only the detail column and leave the draft editable.
    static func reference(lines: [String], boxes: [CGRect]) -> String? {
        guard boxes.count == lines.count else { return nil }
        let rows = zip(lines, boxes).map { ReferenceLine(text: $0.0, box: $0.1) }
            .filter { !$0.key.isEmpty && !$0.key.hasPrefix("uid") }
            .sorted { $0.box.midY > $1.box.midY }
        if let checklist = rows.first(where: { $0.key == "setup checklist" }) {
            return setupNote(rows, heading: checklist)
        }
        guard let area = rows.first(where: { $0.key == "current area" }),
              rows.contains(where: { $0.key == "stop tracking" }) else { return nil }
        let panel = rows.filter { area.aligned($0) }
        guard let title = panel.last(where: { $0.box.midY > area.box.maxY }),
              let step = panel.first(where: { $0.box.midY < area.box.minY }),
              step.key != "stop tracking", area.box.midY - step.box.midY < 5 * area.box.height else { return nil }
        var note = ["Tracked quest · " + title.text, step.text]
        if let timer = panel.first(where: { $0.key.hasPrefix("time remaining") }) {
            note.append("At capture · " + timer.text)
        }
        return note.joined(separator: "\n")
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
    func aligned(_ line: Self) -> Bool {
        abs(line.box.minX - box.minX) <= 5 * box.height
    }
}
