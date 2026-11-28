import XCTest

/// Drives the app from the Mac for walkthroughs in the simulator. A script writes one command at a time to
/// /tmp/realchess-sim/command.json; this test carries it out on the real interface and writes back the result:
/// a tap on a labelled button or link, typing into a text field, or the accessibility tree of what's on screen.
final class DriverTests: XCTestCase {
    private let folder = URL(fileURLWithPath: "/tmp/realchess-sim", isDirectory: true)

    func testDrive() throws {
        continueAfterFailure = true
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let app = XCUIApplication()
        if let arguments = ProcessInfo.processInfo.environment["DRIVER_ARGS"], !arguments.isEmpty {
            app.launchArguments = arguments.split(separator: " ").map(String.init)
        }
        app.launch()
        write("ready", to: "driver-ready.txt")
        let commandURL = folder.appendingPathComponent("command.json")
        let deadline = Date.now.addingTimeInterval(60 * 60)
        while Date.now < deadline {
            guard let data = try? Data(contentsOf: commandURL),
                  let command = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                Thread.sleep(forTimeInterval: 0.3)
                continue
            }
            try? FileManager.default.removeItem(at: commandURL)
            let id = command["id"] as? String ?? "0"
            let argument = command["argument"] as? String ?? ""
            let result: String
            switch command["action"] as? String {
            case "tap":
                result = tap(app, matching: NSPredicate(format: "label ==[c] %@ OR identifier ==[c] %@", argument, argument), named: argument)
            case "tapContains":
                result = tap(app, matching: NSPredicate(format: "label CONTAINS[c] %@", argument), named: argument)
            case "type":
                let field = app.textFields.firstMatch
                if field.waitForExistence(timeout: 3) {
                    field.tap()
                    field.typeText(argument)
                    result = "typed \(argument)"
                } else {
                    result = "no text field on screen"
                }
            case "submit":
                let field = app.textFields.firstMatch
                if field.exists { field.typeText("\n") }
                result = "submitted"
            case "tree":
                result = app.debugDescription
            case "scroll", "scrollUp":
                // Scrolls the main window's list, so what's below (or above) comes into view.
                let list = app.collectionViews.firstMatch.exists ? app.collectionViews.firstMatch : app.scrollViews.firstMatch
                if list.exists {
                    if command["action"] as? String == "scroll" { list.swipeUp() } else { list.swipeDown() }
                    result = "scrolled"
                } else {
                    result = "nothing to scroll"
                }
            case "quit":
                write("bye", to: "result-\(id).txt")
                return
            default:
                result = "unknown command"
            }
            write(result, to: "result-\(id).txt")
        }
    }

    private func tap(_ app: XCUIApplication, matching predicate: NSPredicate, named name: String) -> String {
        let candidates = app.descendants(matching: .any).matching(predicate)
        let element = candidates.allElementsBoundByIndex.first { $0.isHittable } ?? candidates.firstMatch
        guard element.waitForExistence(timeout: 4) else { return "not found: \(name)" }
        guard element.isHittable else { return "found but not tappable (disabled or hidden): \(name)" }
        element.tap()
        return "tapped \(name)"
    }

    private func write(_ text: String, to name: String) {
        try? text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }
}
