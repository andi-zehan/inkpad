import XCTest

/// Export from the editor's export strip: this page or the whole notebook, as PDF or PNG,
/// through the system Save dialog. The library offers no export.
final class ExportUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launch()
    }

    /// Opens the export strip, picks a format and a scope, then taps its Export button.
    private func export(_ format: String, wholeNotebook: Bool) {
        app.openNotebookIfNeeded()
        XCTAssertTrue(app.otherElements["pageStrip"].waitForExistence(timeout: 10))
        let options = app.buttons["exportOptions"]
        if options.exists {
            options.tap()
        } else {
            app.buttons["More page actions"].tap()
            app.buttons["Export"].tap()
        }
        let formatButton = app.buttons[format]
        XCTAssertTrue(formatButton.waitForExistence(timeout: 3), "export strip opens")
        XCTAssertLessThan(app.buttons["PNG"].frame.minX, app.buttons["PDF"].frame.minX, "PNG comes before PDF")
        formatButton.tap()
        app.buttons[wholeNotebook ? "Whole Notebook" : "This Page"].tap()
        XCTAssertTrue(app.buttons[format].isSelected)
        XCTAssertTrue(app.buttons[wholeNotebook ? "Whole Notebook" : "This Page"].isSelected)
        add(XCTAttachment(screenshot: app.screenshot()).named("export-strip"))
        app.buttons["exportConfirm"].tap()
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
        export("PDF", wholeNotebook: false)
        saveInDialog(expectedName: "-001")
    }

    func testExportPageAsPNG() {
        export("PNG", wholeNotebook: false)
        saveInDialog(expectedName: "-001")
    }

    func testExportNotebookAsPDF() {
        export("PDF", wholeNotebook: true)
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
        export("PNG", wholeNotebook: true)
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
