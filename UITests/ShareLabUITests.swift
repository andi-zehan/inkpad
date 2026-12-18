import XCTest

/// Experiment, not a regression test: runs the debug-only Share Lab (`Inkpad/ShareLab.swift`).
/// Each variant gets a fresh launch, then three shares: one cold, two warm. The app's
/// own timings are printed as "SHARELAB-RESULT" lines and attached to the test.
final class ShareLabUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = true
        app = XCUIApplication()
    }

    func testThisPagePDF() { measureAll(wholeNotebook: false) }
    func testWholeNotebookPDF() { measureAll(wholeNotebook: true) }

    private func measureAll(wholeNotebook: Bool) {
        var report: [String] = []
        for variant in ["A", "F", "B", "C", "D", "E", "S"] {
            app.terminate()
            app.launch()
            app.openNotebookIfNeeded()
            XCTAssertTrue(app.otherElements["pageStrip"].waitForExistence(timeout: 10))
            if wholeNotebook { ensurePages(3) }
            openStrip()
            app.buttons["PDF"].tap()
            app.buttons[wholeNotebook ? "Whole Notebook" : "This Page"].tap()
            sleep(2) // Let launch work and B's preparation settle.
            let results = app.descendants(matching: .any)["shareLabResults"]
            for run in 1...3 {
                app.buttons["shareLab.\(variant)"].tap()
                let deadline = Date().addingTimeInterval(40)
                while lineCount(results) < run && Date() < deadline { usleep(100_000) }
                sleep(1)
                add(XCTAttachment(screenshot: app.screenshot()).named("\(variant)-\(run)"))
                dismissSheet()
            }
            let lines = (results.value as? String ?? "").components(separatedBy: "\n")
            let tagged = lines.map { "\(wholeNotebook ? "whole" : "page") \($0)" }
            for line in tagged { print("SHARELAB-RESULT \(line)") }
            report += tagged
        }
        let attachment = XCTAttachment(string: report.joined(separator: "\n"))
        attachment.name = "share-lab-\(wholeNotebook ? "whole" : "page")"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func lineCount(_ results: XCUIElement) -> Int {
        guard results.exists, let value = results.value as? String, !value.isEmpty else { return 0 }
        return value.components(separatedBy: "\n").count
    }

    private func openStrip() {
        let options = app.buttons["exportOptions"]
        if options.exists {
            options.tap()
        } else {
            app.buttons["More page actions"].tap()
            app.buttons["Export"].tap()
        }
        XCTAssertTrue(app.buttons["shareLab.A"].waitForExistence(timeout: 3))
    }

    /// Adds pages with the sidebar until the notebook has `count`.
    private func ensurePages(_ count: Int) {
        app.buttons["Pages"].tap()
        let add = app.buttons["Add Page"]
        XCTAssertTrue(add.waitForExistence(timeout: 3))
        while app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Page '")).count < count { add.tap() }
        app.buttons["Pages"].tap()
    }

    /// Closes a share sheet popover or the Save dialog.
    private func dismissSheet() {
        for _ in 0..<3 {
            let dismiss = app.otherElements["PopoverDismissRegion"].firstMatch
            if dismiss.exists { dismiss.tap() }
            else if app.buttons["Cancel"].exists { app.buttons["Cancel"].tap() }
            else if app.buttons["Close"].exists { app.buttons["Close"].tap() }
            else { return }
            sleep(1)
        }
    }
}
