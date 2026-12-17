import XCTest

/// Export from the editor: this page or the whole notebook, as PDF or PNG, through the
/// system Save dialog. The library offers no export.
final class ExportUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launch()
    }

    /// Opens the Export menu and picks a choice. Menus drop accessibility identifiers, so
    /// choices are found by label; "PDF" is in both sections, `index` 0 for This Page and 1
    /// for Whole Notebook.
    private func export(_ choice: String, index: Int = 0) {
        app.openNotebookIfNeeded()
        XCTAssertTrue(app.otherElements["pageStrip"].waitForExistence(timeout: 10))
        let export = app.buttons["Export"]
        if export.exists {
            export.tap()
        } else {
            app.buttons["More page actions"].tap()
            app.buttons["Export"].tap()
        }
        let item = app.buttons.matching(identifier: choice).element(boundBy: index)
        XCTAssertTrue(item.waitForExistence(timeout: 3), "\(choice) is in the menu")
        item.tap()
    }

    /// The Save dialog runs in another process; its Save button and file name field are
    /// what XCUITest can see. Checks the suggested name, saves, then checks the dialog
    /// closed without an error. The dialog can take a while to load, the first time especially.
    private func saveInDialog(expectedName: String? = nil, file: StaticString = #filePath, line: UInt = #line) {
        let save = app.buttons["DOCPicker.actionButton"]
        XCTAssertTrue(save.waitForExistence(timeout: 30), "Save dialog appears", file: file, line: line)
        let field = app.textFields["DOCPicker.filenameTextField"]
        if let expectedName {
            let name = field.value as? String ?? ""
            XCTAssertTrue(name.hasSuffix(expectedName), "suggested name “\(name)” ends with “\(expectedName)”",
                          file: file, line: line)
        }
        // A tap while the dialog is still loading is ignored, so tap again until it closes.
        // Saving over an earlier export asks first.
        let replace = app.buttons["Replace"]
        for _ in 0..<3 where save.exists {
            if save.isHittable { save.tap() }
            if replace.waitForExistence(timeout: 3) { replace.tap() }
            _ = save.waitForNonExistence(timeout: 10)
        }
        XCTAssertFalse(save.exists, "Save dialog closes", file: file, line: line)
        XCTAssertFalse(app.alerts["Inkpad"].exists, "no error", file: file, line: line)
        XCTAssertTrue(app.otherElements["pageStrip"].exists, file: file, line: line)
    }

    /// The page on screen is the first page of a notebook opened fresh in these tests.
    func testExportPageAsPDF() {
        export("PDF")
        saveInDialog(expectedName: "-001")
    }

    func testExportPageAsPNG() {
        export("PNG")
        saveInDialog(expectedName: "-001")
    }

    func testExportNotebookAsPDF() {
        export("PDF", index: 1)
        saveInDialog()
    }

    /// Several files: the dialog picks a folder, so there is no single name to check.
    func testExportNotebookAsPNGs() {
        app.openNotebookIfNeeded()
        XCTAssertTrue(app.otherElements["pageStrip"].waitForExistence(timeout: 10))
        // Make sure there are at least two pages, so this is a multi-file save.
        let strip = app.otherElements["pageStrip"]
        if (strip.value as? String ?? "").hasSuffix(" of 1") {
            let addPage = app.buttons["Add Page"]
            if !addPage.exists { app.buttons["Pages"].tap() }
            XCTAssertTrue(addPage.waitForExistence(timeout: 10))
            addPage.tap()
            app.buttons["Pages"].tap()
            XCTAssertTrue(addPage.waitForNonExistence(timeout: 5))
        }
        export("PNGs, One per Page")
        saveInDialog()
    }

    func testLibraryHasNoExport() {
        app.showLibrary()
        let notebook = app.buttons.matching(identifier: "notebook").firstMatch
        XCTAssertTrue(notebook.waitForExistence(timeout: 5))
        notebook.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Move"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Export PDF"].exists)
    }
}
