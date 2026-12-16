import XCTest

/// PDF export opens the system Save dialog, from the editor and from the library, and saves.
final class ExportUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launch()
    }

    /// The Save dialog runs in another process; its Save button and file name field are
    /// what XCUITest can see. Saves, then checks the dialog closed without an error.
    private func saveInDialog(file: StaticString = #filePath, line: UInt = #line) {
        let save = app.buttons["DOCPicker.actionButton"]
        XCTAssertTrue(save.waitForExistence(timeout: 5), "Save dialog appears", file: file, line: line)
        let name = app.textFields["DOCPicker.filenameTextField"].value as? String ?? ""
        XCTAssertFalse(name.isEmpty, "file name is suggested", file: file, line: line)
        save.tap()
        // Saving over an earlier export asks first.
        let replace = app.buttons["Replace"]
        if replace.waitForExistence(timeout: 2) { replace.tap() }
        XCTAssertTrue(save.waitForNonExistence(timeout: 5), "Save dialog closes", file: file, line: line)
        XCTAssertFalse(app.alerts["Inkpad"].exists, "no error", file: file, line: line)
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
        saveInDialog()
        XCTAssertTrue(app.otherElements["pageStrip"].exists)
    }

    func testExportFromLibrary() {
        app.showLibrary()
        let notebook = app.buttons.matching(identifier: "notebook").firstMatch
        XCTAssertTrue(notebook.waitForExistence(timeout: 5))
        notebook.press(forDuration: 1.2)
        let export = app.buttons["Export PDF"]
        XCTAssertTrue(export.waitForExistence(timeout: 3))
        export.tap()
        saveInDialog()
    }
}
