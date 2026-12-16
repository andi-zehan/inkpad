import XCTest

/// PDF export opens the share sheet, from the editor and from the library.
final class ExportUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launch()
    }

    /// The share sheet runs in another process; its list view is what XCUITest can see.
    private func assertShareSheet(file: StaticString = #filePath, line: UInt = #line) {
        let sheet = app.otherElements["ActivityListView"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 10), "share sheet appears", file: file, line: line)
    }

    func testExportFromEditor() {
        app.openNotebookIfNeeded()
        XCTAssertTrue(app.otherElements["pageStrip"].waitForExistence(timeout: 10))
        let export = app.buttons["Export PDF"]
        if export.exists {
            export.tap()
        } else {
            app.buttons["More page actions"].tap()
            app.buttons["Export PDF"].tap()
        }
        assertShareSheet()
    }

    func testExportFromLibrary() {
        app.showLibrary()
        let notebook = app.buttons.matching(identifier: "notebook").firstMatch
        XCTAssertTrue(notebook.waitForExistence(timeout: 5))
        notebook.press(forDuration: 1.2)
        let export = app.buttons["Export PDF"]
        XCTAssertTrue(export.waitForExistence(timeout: 3))
        export.tap()
        assertShareSheet()
    }
}
