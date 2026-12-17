import XCTest

/// The library: creating, renaming, moving and deleting notebooks and folders.
final class LibraryUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launch()
        app.showLibrary()
    }

    private func notebook(_ name: String) -> XCUIElement {
        app.buttons.matching(identifier: "notebook").matching(NSPredicate(format: "label == %@", name)).firstMatch
    }

    private func folder(_ name: String) -> XCUIElement {
        app.buttons.matching(identifier: "folder").matching(NSPredicate(format: "label == %@", name)).firstMatch
    }

    private func replaceText(in field: XCUIElement, with text: String) {
        field.tap()
        let current = (field.value as? String) ?? ""
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count + 5) + text)
    }

    private func menu(on tile: XCUIElement, choose action: String) {
        tile.press(forDuration: 1.2)
        let button = app.buttons[action]
        XCTAssertTrue(button.waitForExistence(timeout: 3), "context menu shows \(action)")
        button.tap()
    }

    private func rename(_ tile: XCUIElement, to name: String) {
        menu(on: tile, choose: "Rename")
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        replaceText(in: field, with: name)
        app.alerts.buttons["Rename"].tap()
    }

    private func delete(_ tile: XCUIElement) {
        menu(on: tile, choose: "Delete")
        let confirm = app.alerts.buttons["Delete"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 3))
        confirm.tap()
    }

    func testCreateRenameMoveAndDelete() {
        let tag = String(UUID().uuidString.prefix(4))
        let folderName = "Folder \(tag)", notebookName = "Notes \(tag)", renamed = "Renamed \(tag)"

        // A folder, named when it's created.
        app.navigationBars.buttons["New Folder"].tap()
        let folderField = app.alerts.textFields.firstMatch
        XCTAssertTrue(folderField.waitForExistence(timeout: 3))
        replaceText(in: folderField, with: folderName)
        app.alerts.buttons["Create"].tap()
        XCTAssertTrue(folder(folderName).waitForExistence(timeout: 3))

        // A second folder can't take the same name, whatever its case.
        app.navigationBars.buttons["New Folder"].tap()
        XCTAssertTrue(folderField.waitForExistence(timeout: 3))
        replaceText(in: folderField, with: folderName.lowercased())
        XCTAssertFalse(app.alerts.buttons["Create"].isEnabled, "a duplicate folder name can't be created")
        app.alerts.buttons["Cancel"].tap()

        // A landscape notebook opens as soon as it's created.
        app.navigationBars.buttons["New Notebook"].tap()
        let nameField = app.textFields["notebookName"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 3))
        replaceText(in: nameField, with: notebookName)
        app.buttons["Landscape"].tap()
        add(XCTAttachment(screenshot: app.screenshot()).named("new-notebook-sheet"))
        app.buttons["Create"].tap()
        XCTAssertTrue(app.otherElements["pageStrip"].waitForExistence(timeout: 5), "the new notebook opens")
        add(XCTAttachment(screenshot: app.screenshot()).named("new-landscape-notebook"))
        app.showLibrary()
        XCTAssertTrue(notebook(notebookName).waitForExistence(timeout: 3))
        add(XCTAttachment(screenshot: app.screenshot()).named("library"))

        // Renaming survives a relaunch, and a relaunch from the library stays in the library.
        rename(notebook(notebookName), to: renamed)
        XCTAssertTrue(notebook(renamed).waitForExistence(timeout: 3))
        app.terminate()
        app.launch()
        XCTAssertTrue(notebook(renamed).waitForExistence(timeout: 10), "the new name is kept")

        // Move the notebook into the folder.
        menu(on: notebook(renamed), choose: "Move")
        let destination = app.collectionViews.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", folderName)).firstMatch
        XCTAssertTrue(destination.waitForExistence(timeout: 3))
        destination.tap()
        XCTAssertTrue(notebook(renamed).waitForNonExistence(timeout: 3), "the notebook leaves the top level")
        folder(folderName).tap()
        XCTAssertTrue(app.navigationBars[folderName].waitForExistence(timeout: 3))
        XCTAssertTrue(notebook(renamed).waitForExistence(timeout: 3), "the notebook is in the folder")

        // Closing a notebook returns to the folder it was opened from.
        notebook(renamed).tap()
        XCTAssertTrue(app.buttons["Library"].waitForExistence(timeout: 5))
        app.buttons["Library"].tap()
        XCTAssertTrue(app.navigationBars[folderName].waitForExistence(timeout: 3))

        // Delete the notebook, then the folder.
        delete(notebook(renamed))
        XCTAssertTrue(notebook(renamed).waitForNonExistence(timeout: 3))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(folder(folderName).waitForExistence(timeout: 3))
        delete(folder(folderName))
        XCTAssertTrue(folder(folderName).waitForNonExistence(timeout: 3))
    }
}
