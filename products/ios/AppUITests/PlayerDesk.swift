import XCTest

/// Hands the simulator's screen and touch to someone trying the app from elsewhere.
/// `tools/player_tests/phone_desk.py` leaves one action at a time in a folder and collects the next picture.
final class PlayerDesk: XCTestCase {
    private struct Action: Decodable {
        let number: Int
        let kind: String
        let x: Double?, y: Double?, toX: Double?, toY: Double?
        let text: String?
        let seconds: Double?
    }

    @MainActor
    func testLendThePhone() throws {
        guard let path = ProcessInfo.processInfo.environment["PLAYER_DESK"] else {
            throw XCTSkip("Only tools/player_tests/phone_desk.py opens the desk.")
        }
        // A tap that XCTest cannot deliver is part of someone's visit, not the end of the desk.
        continueAfterFailure = true
        let desk = URL(fileURLWithPath: path, isDirectory: true)
        let waiting = desk.appendingPathComponent("action.json")
        let closed = desk.appendingPathComponent("closed").path
        // The Home Screen covers the whole display, so its coordinates also reach the app, alerts and the keyboard.
        let screen = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let app = XCUIApplication()
        var last = 0
        try Data().write(to: desk.appendingPathComponent("open"))
        while !FileManager.default.fileExists(atPath: closed) {
            guard let data = try? Data(contentsOf: waiting),
                  let action = try? JSONDecoder().decode(Action.self, from: data), action.number > last else {
                pause(0.05)
                continue
            }
            last = action.number
            let note = perform(action, on: screen, app: app)
            try settledPicture().write(to: desk.appendingPathComponent("\(last).jpg"))
            // The note arrives last: it says that the picture beside it is complete.
            try Data(note.utf8).write(to: desk.appendingPathComponent("\(last).txt"), options: .atomic)
        }
    }

    @MainActor
    private func perform(_ action: Action, on screen: XCUIApplication, app: XCUIApplication) -> String {
        func point(_ x: Double?, _ y: Double?) -> XCUICoordinate? {
            guard let x, let y, (0...1).contains(x), (0...1).contains(y) else { return nil }
            return screen.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
        }
        switch action.kind {
        case "tap":
            guard let place = point(action.x, action.y) else { return "outside the screen" }
            place.tap()
        case "hold":
            guard let place = point(action.x, action.y) else { return "outside the screen" }
            place.press(forDuration: 1.1)
        case "swipe":
            guard let start = point(action.x, action.y), let end = point(action.toX, action.toY) else {
                return "outside the screen"
            }
            start.press(forDuration: 0.05, thenDragTo: end)
        case "type":
            guard app.state == .runningForeground, app.keyboards.firstMatch.exists else { return "no keyboard" }
            app.typeText(action.text ?? "")
        case "home":
            XCUIDevice.shared.press(.home)
        case "wait":
            pause(min(max(action.seconds ?? 2, 0), 20))
        default:
            break // "look" only takes the picture.
        }
        return ""
    }

    /// Waits for movement to end, but not for decoration that never rests.
    @MainActor
    private func settledPicture() -> Data {
        // A rented Mac can take a second to answer a touch. A picture from before that reads as a dead button.
        pause(1.2)
        var picture = XCUIScreen.main.screenshot()
        for _ in 0..<4 {
            pause(0.25)
            let next = XCUIScreen.main.screenshot()
            let rested = next.pngRepresentation == picture.pngRepresentation
            picture = next
            if rested { break }
        }
        return picture.image.jpegData(compressionQuality: 0.75) ?? picture.pngRepresentation
    }

    @MainActor
    private func pause(_ seconds: Double) {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: seconds))
    }
}
