import XCTest

/// Finger navigation in the page strip, driven with simulated finger touches.
/// Runs against whatever notebook the Simulator's Inkpad already has.
final class PageStripUITests: XCTestCase {
    private var app: XCUIApplication!
    private var strip: XCUIElement { app.otherElements["pageStrip"] }

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launch()
        XCTAssertTrue(strip.waitForExistence(timeout: 10))
    }

    private var position: (page: Int, count: Int) {
        let parts = (strip.value as? String ?? "").split(separator: " ")
        return (Int(parts[1]) ?? 0, Int(parts[3]) ?? 0)
    }

    private func waitForPage(_ page: Int, count: Int? = nil, file: StaticString = #filePath, line: UInt = #line) {
        let expected = "Page \(page) of \(count ?? position.count)"
        let matched = NSPredicate(format: "value == %@", expected)
        let result = XCTWaiter.wait(for: [expectation(for: matched, evaluatedWith: strip)], timeout: 3)
        XCTAssertEqual(result, .completed, "expected \(expected), strip says \(strip.value ?? "nothing")", file: file, line: line)
    }

    /// Drags slowly from right to left and holds, past the last page.
    private func pullLeft() {
        let start = strip.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
        let end = strip.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
    }

    func testSwipeTurnsPages() {
        if position.count == 1 {
            pullLeft()
            waitForPage(2, count: 2)
            strip.swipeRight()
            waitForPage(1)
        }
        XCTAssertEqual(position.page, 1)
        strip.swipeLeft()
        waitForPage(2)
        strip.swipeRight()
        waitForPage(1)
    }

    func testPullPastLastPageAddsPage() {
        let count = position.count
        for _ in 1..<count { strip.swipeLeft() }
        waitForPage(count, count: count)
        pullLeft()
        waitForPage(count + 1, count: count + 1)
    }

    /// Adding a page is an undo step: undo removes it and shows the page before, even
    /// from another page; redo brings it back and shows it.
    func testUndoAndRedoAddingAPage() {
        let count = position.count
        for _ in 1..<count { strip.swipeLeft() }
        waitForPage(count, count: count)
        pullLeft()
        waitForPage(count + 1, count: count + 1)

        app.buttons["Undo"].tap()
        waitForPage(count, count: count)
        app.buttons["Redo"].tap()
        waitForPage(count + 1, count: count + 1)

        strip.swipeRight()
        waitForPage(count)
        app.buttons["Undo"].tap()
        waitForPage(count, count: count)
    }
}

/// Rotation keeps the current page and fits it to the new window shape.
final class RotationUITests: XCTestCase {
    func testRotationKeepsPageAndFits() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launch()
        let strip = app.otherElements["pageStrip"]
        XCTAssertTrue(strip.waitForExistence(timeout: 10))
        strip.swipeLeft()
        let page = strip.value as? String
        XCTAssertEqual(page?.hasPrefix("Page 2 "), true, "precondition: on page 2, strip says \(page ?? "nothing")")

        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        XCTAssertEqual(strip.value as? String, page, "rotating must keep the current page")
        XCTAssertGreaterThan(strip.frame.width, strip.frame.height, "the strip follows the landscape window")
        add(XCTAttachment(screenshot: app.screenshot()).named("landscape"))

        strip.swipeRight()
        let back = NSPredicate(format: "value BEGINSWITH %@", "Page 1 ")
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: back, evaluatedWith: strip)], timeout: 3), .completed,
                       "swiping still turns pages in landscape")

        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        add(XCTAttachment(screenshot: app.screenshot()).named("portrait-again"))
    }
}

private extension XCTAttachment {
    func named(_ name: String) -> XCTAttachment { self.name = name; lifetime = .keepAlways; return self }
}
