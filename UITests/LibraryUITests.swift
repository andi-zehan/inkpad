import XCTest

/// The library: creating, renaming, recolouring, moving and deleting notebooks and folders,
/// Recently Deleted, and undo and redo.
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

    /// Moves it to Recently Deleted: no confirmation.
    private func delete(_ tile: XCUIElement) {
        menu(on: tile, choose: "Delete")
    }

    private func createFolder(_ name: String, color: String? = nil) {
        app.navigationBars.buttons["New Folder"].tap()
        let field = app.textFields["folderName"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        replaceText(in: field, with: name)
        if let color { app.buttons[color].tap() }
        app.buttons["Create"].tap()
        XCTAssertTrue(folder(name).waitForExistence(timeout: 3))
    }

    private func deletedItem(_ name: String) -> XCUIElement {
        app.buttons.matching(identifier: "deletedItem").matching(NSPredicate(format: "label == %@", name)).firstMatch
    }

    /// A quick note opens straight away on blank paper; its style and cover change inside it.
    /// A notebook gets its cover and paper when it's created.
    func testQuickNoteAndNotebookStyles() {
        app.navigationBars.buttons["Quick Note"].tap()
        XCTAssertTrue(app.otherElements["pageStrip"].waitForExistence(timeout: 5), "the quick note opens")
        app.buttons["styleOptions"].tap()
        let blank = app.buttons["Blank paper"]
        XCTAssertTrue(blank.waitForExistence(timeout: 3))
        XCTAssertTrue(blank.isSelected, "quick notes start blank")
        XCTAssertTrue(app.buttons["No cover"].isSelected, "quick notes have no cover")
        app.buttons["Lined paper"].tap()
        XCTAssertTrue(app.buttons["Lined paper"].isSelected)
        app.buttons["Navy cover"].tap()
        XCTAssertTrue(app.buttons["Navy cover"].isSelected)
        add(XCTAttachment(screenshot: app.screenshot()).named("quick-note-style"))
        // Undo closes the strip, like any other undo.
        app.buttons["Undo"].tap()
        app.buttons["styleOptions"].tap()
        XCTAssertTrue(app.buttons["No cover"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["No cover"].isSelected, "the cover change is undone")
        XCTAssertTrue(app.buttons["Lined paper"].isSelected, "only the cover change is undone")
        app.buttons["Navy cover"].tap()
        let noteName = "Capture \(UUID().uuidString.prefix(6))"
        app.buttons["Rename notebook"].tap()
        let title = app.alerts.textFields.firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 3))
        title.tap()
        title.typeText(noteName)
        app.alerts.buttons["Save"].tap()
        app.showLibrary()
        XCTAssertTrue(notebook(noteName).waitForExistence(timeout: 3))
        add(XCTAttachment(screenshot: app.screenshot()).named("library-with-cover"))

        let name = "Covered \(String(UUID().uuidString.prefix(4)))"
        app.navigationBars.buttons["New Notebook"].tap()
        let nameField = app.textFields["notebookName"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 3))
        replaceText(in: nameField, with: name)
        app.buttons["Burgundy cover"].tap()
        app.buttons["Dotted paper"].tap()
        add(XCTAttachment(screenshot: app.screenshot()).named("new-notebook-cover-paper"))
        app.buttons["Create"].tap()
        XCTAssertTrue(app.otherElements["pageStrip"].waitForExistence(timeout: 5))
        app.buttons["styleOptions"].tap()
        XCTAssertTrue(app.buttons["Dotted paper"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["Dotted paper"].isSelected)
        XCTAssertTrue(app.buttons["Burgundy cover"].isSelected)
        add(XCTAttachment(screenshot: app.screenshot()).named("dotted-notebook"))
        app.showLibrary()
        XCTAssertTrue(notebook(name).waitForExistence(timeout: 3))
    }

    func testCreateRenameMoveAndDelete() {
        let tag = String(UUID().uuidString.prefix(4))
        let folderName = "Folder \(tag)", notebookName = "Notes \(tag)", renamed = "Renamed \(tag)"

        // A folder, named when it's created.
        createFolder(folderName)

        // A second folder can't take the same name, whatever its case.
        app.navigationBars.buttons["New Folder"].tap()
        let folderField = app.textFields["folderName"]
        XCTAssertTrue(folderField.waitForExistence(timeout: 3))
        replaceText(in: folderField, with: folderName.lowercased())
        XCTAssertTrue(app.staticTexts["There is already a folder with this name here."].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Create"].isEnabled, "a duplicate folder name can't be created")
        app.buttons["Cancel"].tap()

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

    func testRecentlyDeletedUndoAndColors() {
        let tag = String(UUID().uuidString.prefix(4))
        let name = "Bin \(tag)"

        // A folder with a colour chosen at creation, recoloured later.
        createFolder(name, color: "Green")
        add(XCTAttachment(screenshot: app.screenshot()).named("green-folder"))
        menu(on: folder(name), choose: "Color")
        let purple = app.buttons["Purple"]
        XCTAssertTrue(purple.waitForExistence(timeout: 3))
        purple.tap()
        add(XCTAttachment(screenshot: app.screenshot()).named("purple-folder"))

        // Deleting needs no confirmation; the banner's Undo brings the folder back.
        delete(folder(name))
        XCTAssertTrue(folder(name).waitForNonExistence(timeout: 3), "the folder leaves the library")
        let bannerUndo = app.buttons["bannerUndo"]
        XCTAssertTrue(bannerUndo.waitForExistence(timeout: 3), "a banner offers Undo")
        add(XCTAttachment(screenshot: app.screenshot()).named("delete-banner"))
        bannerUndo.tap()
        XCTAssertTrue(folder(name).waitForExistence(timeout: 3), "undo brings the folder back")

        // Redo deletes it again, Undo in the toolbar brings it back, Redo once more.
        let undo = app.navigationBars.buttons["Undo"], redo = app.navigationBars.buttons["Redo"]
        redo.tap()
        XCTAssertTrue(folder(name).waitForNonExistence(timeout: 3), "redo deletes again")
        undo.tap()
        XCTAssertTrue(folder(name).waitForExistence(timeout: 3), "toolbar undo brings it back")
        redo.tap()
        XCTAssertTrue(folder(name).waitForNonExistence(timeout: 3))

        // It waits in Recently Deleted, at the end of the top level, and can be recovered.
        let bin = app.buttons["recentlyDeleted"]
        XCTAssertTrue(bin.waitForExistence(timeout: 3), "Recently Deleted appears at the top level")
        add(XCTAttachment(screenshot: app.screenshot()).named("library-with-recently-deleted"))
        bin.tap()
        XCTAssertTrue(app.navigationBars["Recently Deleted"].waitForExistence(timeout: 3))
        XCTAssertTrue(deletedItem(name).waitForExistence(timeout: 3))
        XCTAssertEqual(deletedItem(name).value as? String, "30 days")
        add(XCTAttachment(screenshot: app.screenshot()).named("recently-deleted"))
        deletedItem(name).tap()
        let recover = app.buttons["Recover"]
        XCTAssertTrue(recover.waitForExistence(timeout: 3), "tapping a deleted item offers Recover")
        recover.tap()
        XCTAssertTrue(deletedItem(name).waitForNonExistence(timeout: 3), "the folder leaves Recently Deleted")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(folder(name).waitForExistence(timeout: 3), "the folder is back in the library")

        // Delete Now removes it for good, after a confirmation.
        delete(folder(name))
        XCTAssertTrue(bin.waitForExistence(timeout: 3))
        bin.tap()
        XCTAssertTrue(deletedItem(name).waitForExistence(timeout: 3))
        menu(on: deletedItem(name), choose: "Delete Now")
        let confirm = app.alerts.buttons["Delete"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 3))
        confirm.tap()
        XCTAssertTrue(deletedItem(name).waitForNonExistence(timeout: 3), "Delete Now removes it")
        XCTAssertFalse(app.navigationBars.buttons["Undo"].isEnabled, "Delete Now can't be undone")
    }
}
