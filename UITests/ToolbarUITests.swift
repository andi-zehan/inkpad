import XCTest

/// The writing tools in the toolbar: the pen button and the separate marker button.
final class ToolbarUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launch()
        app.openNotebookIfNeeded()
        XCTAssertTrue(app.otherElements["pageStrip"].waitForExistence(timeout: 10))
    }

    private var penButton: XCUIElement {
        app.buttons.matching(NSPredicate(format: "label ENDSWITH %@", ", pen options")).firstMatch
    }
    private var markerButton: XCUIElement { app.buttons["Marker"] }

    func testMarkerHasItsOwnButtonAndPenReturns() {
        XCTAssertTrue(penButton.waitForExistence(timeout: 3))
        XCTAssertTrue(markerButton.exists)

        // Pick the fountain pen from the pen strip, which no longer lists the marker.
        if !penButton.isSelected { penButton.tap() }
        penButton.tap()
        XCTAssertTrue(app.buttons["Fountain pen"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["Ballpen"].exists)
        XCTAssertEqual(app.buttons.matching(identifier: "Marker").count, 1, "the pen strip should not offer the marker")
        app.buttons["Fountain pen"].tap()

        // One tap to the marker, one tap back to the same pen.
        markerButton.tap()
        XCTAssertTrue(markerButton.isSelected)
        XCTAssertFalse(penButton.isSelected)
        penButton.tap()
        XCTAssertTrue(penButton.isSelected)
        XCTAssertEqual(penButton.label, "Fountain pen, pen options")

        // Tapping the active marker opens its colors.
        markerButton.tap()
        markerButton.tap()
        XCTAssertTrue(app.buttons["Yellow ink"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Black ink"].exists, "the marker palette has no black")

        // Back to the ballpen, the default, for other tests: the first tap selects the pen, the second opens the strip.
        penButton.tap()
        penButton.tap()
        XCTAssertTrue(app.buttons["Ballpen"].waitForExistence(timeout: 3))
        app.buttons["Ballpen"].tap()
    }
}
