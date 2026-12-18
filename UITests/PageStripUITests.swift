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
        app.openNotebookIfNeeded()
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
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.7)
    }

    /// Crosses the add threshold quickly and releases without holding there.
    private func pullQuicklyPastLastPage() {
        let start = strip.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
        let end = strip.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
    }

    /// Drags slowly from left to right and holds, before the first page.
    private func pullRight() {
        let start = strip.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5))
        let end = strip.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.7)
    }

    /// Crosses the add threshold before the first page quickly and releases without holding.
    private func pullQuicklyBeforeFirstPage() {
        let start = strip.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5))
        let end = strip.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
    }

    private func goToFirstPage() {
        for _ in 0..<position.page where position.page > 1 { strip.swipeRight() }
        waitForPage(1)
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

    func testQuickPullPastLastPageDoesNotAddPageWithoutHold() {
        let count = position.count
        for _ in 1..<count { strip.swipeLeft() }
        waitForPage(count, count: count)

        pullQuicklyPastLastPage()
        sleep(1)
        XCTAssertEqual(position.count, count, "a quick pull past the threshold without a hold must not add a page")
        XCTAssertEqual(position.page, count, "a quick pull must leave the last existing page selected")
    }

    func testPullBeforeFirstPageAddsPageAtStart() {
        goToFirstPage()
        let count = position.count
        pullRight()
        waitForPage(1, count: count + 1)
        // The page that was first is now second.
        strip.swipeLeft()
        waitForPage(2, count: count + 1)
    }

    func testQuickPullBeforeFirstPageDoesNotAddPageWithoutHold() {
        goToFirstPage()
        let count = position.count

        pullQuicklyBeforeFirstPage()
        sleep(1)
        XCTAssertEqual(position.count, count, "a quick pull past the threshold without a hold must not add a page")
        XCTAssertEqual(position.page, 1, "a quick pull must leave the first page selected")
    }

    /// Undo removes a page added at the start and shows the page that was first again.
    func testUndoAndRedoAddingAPageAtStart() {
        goToFirstPage()
        let count = position.count
        pullRight()
        waitForPage(1, count: count + 1)

        app.buttons["Undo"].tap()
        waitForPage(1, count: count)
        app.buttons["Redo"].tap()
        waitForPage(1, count: count + 1)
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

/// The thumbnail sidebar: going to pages, page actions and reordering, all undoable.
final class PageSidebarUITests: XCTestCase {
    private var app: XCUIApplication!
    private var strip: XCUIElement { app.otherElements["pageStrip"] }
    private var thumbnails: XCUIElementQuery { app.buttons.matching(identifier: "pageThumbnail") }

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launch()
        app.openNotebookIfNeeded()
        XCTAssertTrue(strip.waitForExistence(timeout: 10))
        app.buttons["Pages"].tap()
        XCTAssertTrue(thumbnails.firstMatch.waitForExistence(timeout: 5))
    }

    private var count: Int { Int((strip.value as? String ?? "").split(separator: " ").last ?? "") ?? 0 }

    private func waitForStrip(_ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        let matched = NSPredicate(format: "value == %@", expected)
        let result = XCTWaiter.wait(for: [expectation(for: matched, evaluatedWith: strip)], timeout: 4)
        XCTAssertEqual(result, .completed, "expected \(expected), strip says \(strip.value ?? "nothing")", file: file, line: line)
    }

    private func menu(onPage number: Int, choose action: String) {
        app.buttons["Page \(number)"].press(forDuration: 1.2)
        let button = app.buttons[action]
        XCTAssertTrue(button.waitForExistence(timeout: 3), "context menu shows \(action)")
        button.tap()
    }

    func testPageActionsAreUndoable() {
        let n = count
        app.buttons["Page 1"].tap()
        waitForStrip("Page 1 of \(n)")

        menu(onPage: 1, choose: "Duplicate")
        waitForStrip("Page 2 of \(n + 1)")
        add(XCTAttachment(screenshot: app.screenshot()).named("sidebar-after-duplicate"))

        menu(onPage: 1, choose: "New Page Before")
        waitForStrip("Page 1 of \(n + 2)")

        menu(onPage: 1, choose: "Delete")
        waitForStrip("Page 1 of \(n + 1)")

        app.buttons["Undo"].tap()   // the deleted page comes back
        waitForStrip("Page 1 of \(n + 2)")
        app.buttons["Undo"].tap()   // the inserted page goes again
        waitForStrip("Page 1 of \(n + 1)")
        app.buttons["Undo"].tap()   // the duplicate goes again
        waitForStrip("Page 1 of \(n)")
    }

    func testLongPressShowsNoKeyboard() {
        app.buttons["Page 1"].press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Duplicate"].waitForExistence(timeout: 3))
        add(XCTAttachment(screenshot: app.screenshot()).named("menu-open"))
        XCTAssertEqual(app.keyboards.count, 0, "opening a page's menu must not bring up the keyboard")
    }

    func testTapThumbnailAndReorder() {
        if count < 2 { app.buttons["Add Page"].tap(); waitForStrip("Page 2 of 2") }
        let n = count
        app.buttons["Page 1"].tap()
        waitForStrip("Page 1 of \(n)")

        // Drag page 2 above page 1: the page on screen (page 1) becomes page 2. Dragging up
        // keeps the finger off the menu, which opens below the pressed thumbnail.
        let first = app.buttons["Page 1"], second = app.buttons["Page 2"]
        second.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
            .press(forDuration: 0.8, thenDragTo: first.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)),
                   withVelocity: .slow, thenHoldForDuration: 0.5)
        waitForStrip("Page 2 of \(n)")

        app.buttons["Undo"].tap()
        waitForStrip("Page 1 of \(n)")

        app.buttons["Page 2"].tap()
        waitForStrip("Page 2 of \(n)")
    }
}

/// Rotation keeps the current page and fits it to the new window shape.
final class RotationUITests: XCTestCase {
    func testRotationKeepsPageAndFits() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launch()
        app.openNotebookIfNeeded()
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

extension XCUIApplication {
    /// Inkpad reopens the last notebook, or shows the library if none was open.
    /// Opens the first notebook at the top of the library, creating one if there is none.
    func openNotebookIfNeeded() {
        let strip = otherElements["pageStrip"]
        let library = navigationBars["Notebooks"]
        let deadline = Date().addingTimeInterval(10)
        while !strip.exists && !library.exists && Date() < deadline { usleep(200_000) }
        guard !strip.exists else { return }
        let notebook = buttons.matching(identifier: "notebook").firstMatch
        if notebook.exists {
            notebook.tap()
        } else {
            navigationBars.buttons["New Notebook"].tap()
            buttons["Create"].tap()
        }
    }

    /// Goes to the library if a notebook is open.
    func showLibrary() {
        let library = navigationBars["Notebooks"]
        let button = buttons["Library"]
        let deadline = Date().addingTimeInterval(10)
        while !button.exists && !library.exists && Date() < deadline { usleep(200_000) }
        if button.exists { button.tap() }
        XCTAssertTrue(library.waitForExistence(timeout: 5))
    }
}

extension XCTAttachment {
    func named(_ name: String) -> XCTAttachment { self.name = name; lifetime = .keepAlways; return self }
}
