import Foundation
import ImageIO
import Vision

/// A possible stack size, paired with the exact text the player must identify.
public struct ScreenshotCount: Equatable, Sendable {
    public let line: String
    public let quantity: Int

    static func candidate(_ text: String) -> Self? {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // A bare number or a marked stack size. Fractions, balances and item names with digits stay ambiguous.
        let pattern = #"(?:^|\s)[xX×]\s*([0-9]+)$|^([0-9]+)$"#
        guard let range = line.range(of: pattern, options: .regularExpression),
              let digits = line[range].split(whereSeparator: { !$0.isNumber }).last,
              let quantity = Int(digits) else { return nil }
        return Self(line: line, quantity: quantity)
    }
}

/// Temporary suggestions for a player-selected screenshot. Only the player identifies the item.
public struct ScreenshotText: Sendable {
    public struct SetupRequirement: Equatable, Sendable {
        public let name: String
        public let quantity: Int
    }

    /// A visible quest-list row, paired with its displayed area. Completion is unknown.
    public struct QuestEntry: Equatable, Sendable {
        public let title: String
        public let area: String
    }

    private let lines: [String]
    private let confident: [String]
    public let referenceNote: String?
    public let setupRequirements: [SetupRequirement]
    public let visibleQuests: [QuestEntry]
    /// A number in the backpack's balance position. The player must identify the currency and confirm it.
    public let backpackBalanceSuggestion: Int?
    init(lines: [String], confident: [String] = [], boxes: [CGRect] = []) {
        self.lines = lines
        self.confident = confident
        let reference = Self.reference(lines: lines, boxes: boxes)
        referenceNote = reference?.note
        setupRequirements = reference?.requirements ?? []
        visibleQuests = reference?.quests ?? []
        backpackBalanceSuggestion = Self.backpackBalance(lines: lines, boxes: boxes)
    }

    private static func backpackBalance(lines: [String], boxes: [CGRect]) -> Int? {
        guard lines.count == boxes.count else { return nil }
        let rows = Array(zip(lines, boxes))
        let hasSortControl = lines.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("default") }
        let headings = rows.compactMap { text, box -> (CGRect, Int?)? in
            let label = text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters).union(.symbols)).lowercased()
            let words = label.split(whereSeparator: \.isWhitespace)
            guard box.minX > 0.5, box.midY > 0.9, let first = words.first,
                  first == "consumables" || (first == "other" && hasSortControl) else { return nil }
            if words.count == 1 { return (box, nil) }
            guard words.count == 2, words[1].allSatisfy(\.isNumber), let amount = Int(words[1]) else { return nil }
            return (box, amount)
        }
        guard headings.count == 1, let heading = headings.first else { return nil }
        var amounts = rows.compactMap { text, box -> Int? in
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard box.minX > heading.0.maxX, abs(box.midY - heading.0.midY) < heading.0.height,
                  !value.isEmpty, value.allSatisfy(\.isNumber) else { return nil }
            return Int(value)
        }
        if let amount = heading.1 { amounts.append(amount) }
        return amounts.count == 1 ? amounts.first : nil
    }

    /// Indicates whether any text could update the bag after an exact catalogue match.
    public var hasAutomaticCounts: Bool { !automaticStacks().isEmpty }

    /// Require both the bag heading and the complete named stack in high-confidence observations.
    /// A price, a bare number or a name beside a different row's quantity is never joined by proximity.
    func automaticStacks() -> [(String, Int)] {
        guard suggestedSubject == .inventory, ScreenshotText(lines: confident).suggestedSubject == .inventory else { return [] }
        let trusted = Set(confident)
        var readings = [String: Set<Int>]()
        var eligible = Set<String>()
        for line in lines {
            guard let count = ScreenshotCount.candidate(line), let name = Self.name(line) else { continue }
            let key = name.lowercased()
            readings[key, default: []].insert(count.quantity)
            if trusted.contains(line) { eligible.insert(key) }
        }
        return eligible.sorted().compactMap { key in
            guard let values = readings[key], values.count == 1, let value = values.first else { return nil }
            return (key, value)
        }
    }

    /// Use the original local capture time only when it has a UTC offset and is not in the future.
    public static func captureTime(_ data: Data) -> Date? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              let exif = info[kCGImagePropertyExifDictionary as String] as? [String: Any],
              let local = exif["DateTimeOriginal"] as? String, let zone = exif["OffsetTimeOriginal"] as? String else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ssXXXXX"
        guard let captured = formatter.date(from: local + zone), captured <= .now else { return nil }
        return captured
    }

    public enum Subject: String, CaseIterable, Sendable {
        case memory = "Moment"
        case inventory = "Inventory"
        case blueprint = "Blueprint"
        case setup = "Setup checklist"
        case placement = "Placement preview"
        case quest = "Quest"
        case taskBoard = "Daily task board"
        case cookingBook = "Cooking book"
        case tradingRack = "Trading Rack"
        case settings = "Settings"
        case other = "Reference"

        public var journalTitle: String { self == .memory ? "" : rawValue + " · Screenshot" }
    }

    /// Suggest a destination, never ownership or unlock status. Incidental HUD numbers are common in photos.
    public var suggestedSubject: Subject? {
        let headings = Set(lines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters).union(.symbols)).lowercased() })
        if headings.contains("setup checklist") || (headings.contains("vignette") && headings.contains("requirements")) { return .setup }
        if headings.contains("confirm"), headings.contains(where: { $0.contains("rotate") }) { return .placement }
        // Desktop OCR can join the keycaps to the controls. Require the companion Exit control for that form.
        if headings.contains("f confirm"), !headings.isDisjoint(with: ["exit", "esc exit"]),
           headings.contains(where: { $0.contains("rotate 90") }) { return .placement }
        if headings.contains("stop tracking") || (headings.contains("current area") && headings.contains("story")) { return .quest }
        if !headings.isDisjoint(with: ["blueprint", "blueprints", "bauplan", "baupläne"]) { return .blueprint }
        if !headings.isDisjoint(with: ["cooking book", "recipe book"]) { return .cookingBook }
        if !headings.isDisjoint(with: ["settings", "einstellungen"]) { return .settings }
        if backpackBalanceSuggestion != nil { return .inventory }
        // “Backpack” is always visible on the desktop HUD, even when the bag is closed.
        if !headings.isDisjoint(with: ["inventory", "bag", "inventar", "consumables", "quick bite pouch"]) { return .inventory }
        if headings.contains("other") && headings.contains(where: { $0.hasPrefix("default") }) { return .inventory }
        return nil
    }

    /// A player can keep individual lines without copying the entire screen into assistant context.
    public var snippets: [String] {
        var seen = Set<String>()
        return lines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.lowercased().hasPrefix("uid") }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }
    public var counts: [ScreenshotCount] { lines.compactMap(ScreenshotCount.candidate) }

    /// Search one picture at a time so terms on unrelated screenshots cannot combine into a hit.
    public func matches(_ phrase: String) -> Bool {
        let terms = phrase.split(whereSeparator: \.isWhitespace)
        return !terms.isEmpty && terms.allSatisfy { term in
            lines.contains { $0.localizedStandardContains(String(term)) }
        }
    }

    public var names: [String] {
        var seen = Set<String>()
        return lines.compactMap(Self.name).filter { seen.insert($0).inserted }
    }

    /// Remove only an explicit stack suffix. A digit can be part of the name itself.
    static func name(_ line: String) -> String? {
        let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = text.replacingOccurrences(of: #"(?:^|\s)[xX×]\s*[0-9]+$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return title.contains(where: \.isLetter) ? title : nil
    }

    /// Reads only the supplied image. No image or transcript is persisted here.
    public static func read(_ data: Data) async throws -> Self {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientation = (properties?[kCGImagePropertyOrientation] as? UInt32)
            .flatMap(CGImagePropertyOrientation.init(rawValue:)) ?? .up
        func recognize(_ level: VNRequestTextRecognitionLevel) throws -> Self {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = level
            request.usesLanguageCorrection = false
            try VNImageRequestHandler(data: data, orientation: orientation, options: [:]).perform([request])
            let results = (request.results ?? []).compactMap { observation in
                observation.topCandidates(1).first.map { (text: $0, box: observation.boundingBox) }
            }
            return Self(lines: results.map { $0.text.string }, confident: results.filter {
                level == .accurate && $0.text.confidence >= 0.95
            }.map { $0.text.string }, boxes: results.map { $0.box })
        }
        do { return try recognize(.accurate) }
        catch {
            // Accurate recognition can fail on a valid image. Both paths produce suggestions for review.
            try Task.checkCancellation()
            return try recognize(.fast)
        }
    }
}
