import XCTest

/// Export from the editor's export strip: this page or the whole notebook, as PDF or PNG,
/// through the system share sheet. The library offers no export.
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

    /// The share sheet. It must open quickly: a lazily made file once froze the app for
    /// about 6 seconds before it appeared. Its header shows the file's name.
    private func shareSheet(expectedName: String? = nil, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let start = Date()
        let caption = app.otherElements["LP.CaptionBar.TopCaption"]
        XCTAssertTrue(caption.waitForExistence(timeout: 10), "share sheet appears", file: file, line: line)
        XCTAssertLessThan(Date().timeIntervalSince(start), 4, "share sheet opens without a freeze", file: file, line: line)
        if let expectedName {
            let name = caption.label
            XCTAssertTrue(name.hasSuffix(expectedName), "share sheet shows “\(name)”, ending with “\(expectedName)”",
                          file: file, line: line)
        }
        add(XCTAttachment(screenshot: app.screenshot()).named("share-sheet"))
        return caption
    }

    /// Picks Save to Files in the share sheet, then saves in the dialog, which runs in
    /// another process and can take a while to load the first time. Saving closes the
    /// export strip.
    private func saveToFiles(expectedName: String? = nil, file: StaticString = #filePath, line: UInt = #line) {
        _ = shareSheet(expectedName: expectedName, file: file, line: line)
        // For images, iPadOS lists Save to Files under View More.
        let saveToFiles = app.cells["Save to Files"]
        if !saveToFiles.exists { app.cells["View More"].tap() }
        XCTAssertTrue(saveToFiles.waitForExistence(timeout: 5), "Save to Files is offered", file: file, line: line)
        saveToFiles.tap()
        let save = app.buttons["DOCPicker.actionButton"]
        XCTAssertTrue(save.waitForExistence(timeout: 30), "Save dialog appears", file: file, line: line)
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
        XCTAssertTrue(app.buttons["exportConfirm"].waitForNonExistence(timeout: 5), "export strip closes", file: file, line: line)
    }

    /// The page on screen is the first page of a notebook opened fresh in these tests.
    func testExportPageAsPDF() {
        export("PDF", wholeNotebook: false)
        saveToFiles(expectedName: "-001")
    }

    func testExportPageAsPNG() {
        export("PNG", wholeNotebook: false)
        saveToFiles(expectedName: "-001")
    }

    func testExportNotebookAsPDF() {
        export("PDF", wholeNotebook: true)
        saveToFiles()
    }

    /// Several files, so there is no single name to check.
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
        saveToFiles()
    }

    /// Closing the share sheet without sending anything keeps the strip open.
    func testCancelKeepsStripOpen() {
        export("PDF", wholeNotebook: false)
        _ = shareSheet()
        let dismiss = app.otherElements["PopoverDismissRegion"].firstMatch
        XCTAssertTrue(dismiss.exists)
        dismiss.tap()
        XCTAssertTrue(app.otherElements["LP.CaptionBar.TopCaption"].waitForNonExistence(timeout: 5), "share sheet closes")
        XCTAssertTrue(app.buttons["exportConfirm"].exists, "export strip stays open")
        XCTAssertFalse(app.alerts["Inkpad"].exists, "no error")
    }

    /// PNGs can go to Photos. The first time, iPadOS asks for permission to add photos.
    func testSavePageImageToPhotos() {
        export("PNG", wholeNotebook: false)
        _ = shareSheet(expectedName: "-001")
        let saveImage = app.cells["Save Image"]
        XCTAssertTrue(saveImage.waitForExistence(timeout: 5), "Save Image is offered")
        saveImage.tap()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for alert in [springboard.alerts.firstMatch, app.alerts.firstMatch] where alert.waitForExistence(timeout: 3) {
            add(XCTAttachment(screenshot: app.screenshot()).named("photos-permission"))
            for label in ["Allow", "Allow Access", "OK"] where alert.buttons[label].firstMatch.exists {
                alert.buttons[label].firstMatch.tap()
                break
            }
        }
        XCTAssertTrue(app.buttons["exportConfirm"].waitForNonExistence(timeout: 10), "export strip closes after saving")
        XCTAssertFalse(app.alerts["Inkpad"].exists, "no error")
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
