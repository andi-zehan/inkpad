// Run from the project root with ./scripts/test-ios --model
import UIKit
import PencilKit

@main
enum NotebookModelHarness {
    @MainActor
    static func main() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: root) }
        let store = try NotebookStore.create(in: root, name: "Test", orientation: .portrait, created: Date())

        // Keep a second, readable page so the last-page rule cannot mask a deletion.
        var manifest = try store.loadManifest()
        let unreadable = UUID()
        manifest.pages.append(unreadable)
        try store.saveManifest(manifest)
        let bytes = Data("invalid".utf8)
        try bytes.write(to: store.pageURL(unreadable))
        let book = NotebookModel(store: store)
        precondition(book.pages[1].hasUnreadableDrawing)
        book.deletePage(book.pages[1])
        let after = try store.loadManifest()
        let saved = try Data(contentsOf: store.pageURL(unreadable))
        precondition(book.pages.count == 2 && after == manifest && saved == bytes)

        // Block the page write with a directory, then remove it and retry closing.
        book.errorMessage = nil
        let id = book.currentPage.id
        let bounds = CGRect(x: 0, y: 0, width: 20, height: 20)
        let image = UIGraphicsImageRenderer(bounds: bounds).image { $0.fill(bounds) }
        book.addPhoto(image, toPageID: id)
        try manager.createDirectory(at: store.pageURL(id), withIntermediateDirectories: false)
        let closed = book.close()
        precondition(!closed && book.errorMessage != nil && book.undoManager.canUndo)
        try manager.removeItem(at: store.pageURL(id))
        let retried = book.close()
        precondition(retried && book.errorMessage == nil)
        let page = try store.loadPage(id)
        precondition(page?.photos.count == 1)
        book.addPhoto(image, toPageID: id)
        precondition(book.currentPage.photos.count == 1, "Closed books ignore late imports")

        // Simulate a delayed picker result after switching pages and reordering.
        let reopened = NotebookModel(store: store)
        let target = reopened.currentPage
        reopened.addPage()
        let visible = reopened.currentPage
        reopened.tapEraser()
        reopened.movePage(from: 0, to: 2)
        reopened.addPhoto(image, toPageID: target.id)
        precondition(target.photos.count == 2 && target.selection == nil)
        precondition(reopened.currentPage === visible && visible.photos.isEmpty && reopened.mode == .eraser)
        reopened.deletePage(target)
        reopened.addPhoto(image, toPageID: target.id)
        precondition(target.photos.count == 2 && visible.photos.isEmpty, "Deleted pages ignore late imports")
        precondition(reopened.close())

        try bytes.write(to: store.manifestURL)
        let locked = NotebookModel(store: store)
        precondition(locked.currentPage.hasUnreadableDrawing && locked.close())
        try checkLibraryHistory(in: root)
        checkInterruptedPaging()
        try await checkPageWindow(in: root, image: image)
        try await checkStyles(in: root, image: image)
        print("PASS: unreadable page protection, failed close and retry, locked close, delayed photo imports")
    }

    @MainActor
    static func checkLibraryHistory(in root: URL) throws {
        let store = LibraryStore(root: root.appendingPathComponent("Library"),
                                 legacyDrawingURL: root.appendingPathComponent("legacy"))
        try store.saveManifest(LibraryManifest(items: []))
        let library = LibraryModel(store: store)
        func folder(_ name: String, in parent: UUID? = nil) -> LibraryItem {
            library.createFolder(name: name, color: .blue, in: parent)
            return library.items(in: parent).last!
        }

        let parent = folder("Parent")
        let child = folder("Child", in: parent.id)
        _ = folder("Child")
        library.delete(child)
        library.delete(parent)
        let deleted = library.manifest?.deleted
        library.recover(child.id)
        precondition(library.folder(child.id)?.name == "Child 2")
        library.undo()
        let saved = try store.loadManifest()
        precondition(saved?.deleted == deleted, "Undo recovery must restore the original deletion")
        library.undo()
        library.undo()
        precondition(library.parent(of: child.id) == parent.id && library.folder(child.id)?.name == "Child")

        library.delete(child)
        precondition(library.banner != nil)
        let other = folder("Other")
        precondition(library.banner == nil, "A new action must dismiss the previous Undo banner")
        library.undo()
        precondition(library.folder(other.id) == nil && library.folder(child.id) == nil)
        library.undo()

        let destination = folder("Destination")
        library.move(parent, to: destination.id)
        library.path = [destination.id, parent.id, child.id]
        library.undo()
        precondition(library.path == [parent.id, child.id], "Back must follow the restored hierarchy")
        library.redo()
        precondition(library.path == [destination.id, parent.id, child.id])
        print("PASS: undo recovery, banner invalidation, navigation after move undo and redo")
    }

    @MainActor
    static func checkPageWindow(in root: URL, image: UIImage) async throws {
        let store = try NotebookStore.create(in: root, name: "Window", orientation: .portrait, created: Date())
        var manifest = try store.loadManifest()
        manifest.pages = (0..<40).map { _ in UUID() }
        try store.saveManifest(manifest)
        let photo = PagePhoto(id: UUID(), image: image, frame: CGRect(x: 10, y: 10, width: 20, height: 20))
        for id in manifest.pages {
            try store.savePage(id, drawing: PKDrawing(), photos: [photo])
        }
        let book = NotebookModel(store: store)
        let strip = PageStripView(pencilDelegate: book)
        strip.frame = CGRect(x: 0, y: 0, width: 900, height: 1100)
        precondition(book.pages.filter(\.isCanvasLoaded).count == 2)
        func checkWindow(_ index: Int) {
            book.showPage(index)
            strip.update(pages: book.pages, current: index)
            precondition(book.currentPage.photos.first?.id == photo.id)
            for (i, page) in book.pages.enumerated() where abs(i - index) > 1 {
                precondition(!page.isCanvasLoaded && page.photos.isEmpty, "Distant page retained at index \(i)")
            }
        }
        // A single editor-level handler must survive canvas replacement. Simulate
        // one tap per registered delegate, including the two-canvas end pages.
        checkWindow(0)
        let pencil = strip.interactions.compactMap { $0 as? UIPencilInteraction }.first!
        let originalMode = book.mode
        for i in [0, 15, 39, 0] {
            checkWindow(i)
            let views: [UIView] = [strip] + book.pages.compactMap(\.attachedCanvas)
            let handlers = views.flatMap(\.interactions).compactMap { $0 as? UIPencilInteraction }
                .filter { $0.delegate === book }
            precondition(handlers.count == 1 && handlers[0] === pencil)
            let previous = book.mode
            for handler in handlers { book.pencilInteractionDidTap(handler) }
            precondition(book.mode == (previous == .eraser ? originalMode : .eraser))
        }
        print("PASS: one Pencil eraser toggle per tap across page changes")
        for i in book.pages.indices { checkWindow(i) }
        checkWindow(0)
        let distant = book.pages[25]
        book.loadThumbnail(for: distant)
        precondition(book.thumbnails.image(for: distant.id) != nil && !distant.isCanvasLoaded)
        let base = Export.fileName(for: book.name)
        let notebookPDF = try await book.export(.pdf, wholeNotebook: true)
        precondition(notebookPDF.count == 1 && notebookPDF[0].name == base && notebookPDF[0].contentType == .pdf)
        precondition(CGPDFDocument(CGDataProvider(data: notebookPDF[0].data as CFData)!)?.numberOfPages == manifest.pages.count)
        let pagePDF = try await book.export(.pdf, wholeNotebook: false)
        precondition(pagePDF.count == 1 && pagePDF[0].name == base + "-001" && pagePDF[0].fullName == base + "-001.pdf")
        precondition(CGPDFDocument(CGDataProvider(data: pagePDF[0].data as CFData)!)?.numberOfPages == 1)
        let pagePNG = try await book.export(.png, wholeNotebook: false)
        precondition(pagePNG.count == 1 && pagePNG[0].fullName == base + "-001.png")
        let pixels = UIImage(data: pagePNG[0].data)!.cgImage!
        precondition(pixels.width == 1786 && pixels.height == 2526, "\(pixels.width) × \(pixels.height)")
        let pagePNGs = try await book.export(.png, wholeNotebook: true)
        precondition(pagePNGs.map(\.name) == (1...manifest.pages.count).map { base + String(format: "-%03d", $0) })
        precondition(pagePNGs.allSatisfy { $0.contentType == .png && UIImage(data: $0.data) != nil })
        precondition(Export.fileName(for: "A/B", pageNumber: 7, pageCount: 1200) == "A-B-0007")
        // Cancel before the second page can be emitted.
        for format in [Export.Format.pdf, .png] {
            let job = Task { @MainActor in
                var emitted = 0
                do {
                    try await book.export(format, wholeNotebook: true, progress: { index, _ in
                        if index == 2 { withUnsafeCurrentTask { $0?.cancel() } }
                    }) { _ in emitted += 1 }
                    preconditionFailure("Export ignored cancellation")
                } catch is CancellationError {
                    precondition(emitted == (format == .png ? 1 : 0))
                }
            }
            try await job.value
        }
        print("PASS: export page and notebook as PDF and PNG, file names, cancellation")
        checkWindow(0)

        book.undoManager.groupsByEvent = false
        book.undoManager.beginUndoGrouping()
        book.deletePage(distant)
        book.undoManager.endUndoGrouping()
        precondition(book.pages.count == 39)
        book.undoManager.undo()
        precondition(book.currentPage === distant && distant.photos.first?.id == photo.id)
        precondition(book.saveNow())
        checkWindow(0)
        book.undoManager.beginUndoGrouping()
        book.duplicatePage(distant)
        book.undoManager.endUndoGrouping()
        precondition(book.currentPage.photos.count == 1 && book.currentPage.photos[0].id != photo.id)
        precondition(book.saveNow())
        checkWindow(0)
        book.undoManager.beginUndoGrouping()
        book.addPhoto(image, toPageID: distant.id)
        book.undoManager.endUndoGrouping()
        // A failed save must pin the edited page even when it leaves the window.
        let manager = FileManager.default
        let url = store.pageURL(distant.id)
        let backup = root.appendingPathComponent("original.page")
        try manager.moveItem(at: url, to: backup)
        try manager.createDirectory(at: url, withIntermediateDirectories: false)
        precondition(!book.saveNow())
        book.showPage(10)
        precondition(distant.isCanvasLoaded && distant.photos.count == 2)
        try manager.removeItem(at: url)
        try manager.moveItem(at: backup, to: url)
        precondition(book.saveNow())
        precondition(!distant.isCanvasLoaded)
        checkWindow(0)
        let saved = try store.loadPage(distant.id)
        precondition(saved?.photos.count == 2, "Late photo import preserved original content")
        book.undoManager.undo()
        precondition(book.saveNow())
        let restored = try store.loadPage(distant.id)
        precondition(restored?.photos.count == 1)

        // Simulate PencilKit reporting a stroke, then evict its canvas before undo.
        checkWindow(0)
        let first = book.currentPage
        let points = [10.0, 60.0].map { x in
            PKStrokePoint(location: CGPoint(x: x, y: 30), timeOffset: x / 100,
                          size: CGSize(width: 4, height: 4), opacity: 1, force: 1, azimuth: 0, altitude: 1)
        }
        let stroke = PKStroke(ink: PKInk(.pen, color: .black),
                              path: PKStrokePath(controlPoints: points, creationDate: Date()))
        book.undoManager.beginUndoGrouping()
        first.canvas.drawing = PKDrawing(strokes: [stroke])
        first.canvasViewDrawingDidChange(first.canvas)
        book.undoManager.endUndoGrouping()
        precondition(book.saveNow())
        checkWindow(20)
        book.undoManager.undo()
        precondition(first.drawing.strokes.isEmpty && book.saveNow())
        checkWindow(21)
        book.undoManager.redo()
        precondition(first.drawing.strokes.count == 1 && book.saveNow())
        checkWindow(0)
        book.undoManager.beginUndoGrouping()
        book.deletePage(first)
        book.undoManager.endUndoGrouping()
        precondition(!first.isCanvasLoaded, "Undo history must release the deleted canvas")
        book.undoManager.undo()
        precondition(book.currentPage === first && first.drawing.strokes.count == 1 && first.photos.count == 1)
        precondition(book.close())

        let corrupt = Data("invalid".utf8)
        try corrupt.write(to: store.pageURL(distant.id))
        let reopened = NotebookModel(store: store)
        let unreadable = reopened.pages[25]
        precondition(!unreadable.isCanvasLoaded)
        reopened.deletePage(unreadable)
        let bytes = try Data(contentsOf: store.pageURL(distant.id))
        precondition(unreadable.hasUnreadableDrawing && bytes == corrupt && !reopened.canExport)
        print("PASS: lazy pages, thumbnails, export, offscreen delete/undo, duplicate, photo import, unreadable content")
    }

    // Drive the same callbacks used when a Pencil lands or a contact becomes a palm.
    @MainActor
    static func checkInterruptedPaging() {
        let strip = PageStripView(frame: CGRect(x: 0, y: 0, width: 900, height: 1100))
        let undo = UndoManager()
        let pages = (0..<2).map { _ in PageModel(size: PageSize.a4Portrait, undoManager: undo) }
        strip.update(pages: pages, current: 0)
        let pager = strip.subviews.compactMap { $0 as? PagerScrollView }.first!
        let observer = strip.gestureRecognizers!.compactMap { $0 as? StripTouchObserver }.first!
        var shown = 0
        strip.onCurrentPageChange = { shown = $0 }
        for pencil in [true, false] {
            strip.scrollViewWillBeginDragging(pager)
            pager.contentOffset.x = 600
            strip.scrollViewDidScroll(pager)
            precondition(shown == 1)
            observer.onNavigationBlocked?(pencil)
            precondition(shown == 0 && pager.contentOffset.x == 0 && strip.currentIndex == 0)
        }
        print("PASS: Pencil and palm cancellation callbacks restore the original page after crossing halfway")
    }

    /// Paper, orientation and cover: what is saved, what new pages get, undo, and old notebooks.
    @MainActor
    static func checkStyles(in root: URL, image: UIImage) async throws {
        // A notebook from before styles: squared, its own page size, no cover.
        let old = try NotebookStore.create(in: root, name: "Old", orientation: .landscape, created: Date())
        var oldManifest = try old.loadManifest()
        precondition(oldManifest.cover == nil && oldManifest.pageStyles == nil && oldManifest.newPageStyle == nil)
        let json = try String(contentsOf: old.manifestURL, encoding: .utf8)
        precondition(!json.contains("pageStyles") && !json.contains("cover"), "old notebooks are written without the new keys")
        let oldBook = NotebookModel(store: old)
        precondition(oldBook.currentPage.paper == .squared && oldBook.currentPage.size == PageSize.a4(.landscape))
        precondition(oldBook.cover == nil && oldBook.newPageStyle == PageStyle(paper: .squared, orientation: .landscape))
        precondition(oldBook.close())
        oldManifest = try old.loadManifest()
        precondition(oldManifest.pageStyles == nil, "opening and closing changes nothing")

        // A quick note: untitled, blank portrait pages.
        let created = Date(timeIntervalSince1970: 1_800_000_000)
        let store = try NotebookStore.create(in: root, name: "", orientation: .landscape, created: created,
                                             style: PageStyle(paper: .blank, orientation: .portrait))
        let book = NotebookModel(store: store)
        let other = try NotebookStore.create(in: root, name: "", orientation: .portrait, created: created)
        let otherBook = NotebookModel(store: other)
        precondition(book.displayName != otherBook.displayName)
        precondition(Export.fileName(for: book.displayName) != Export.fileName(for: otherBook.displayName))
        let destination = otherBook.currentPage.importID
        otherBook.selectOrientation(.landscape)
        otherBook.addPhoto(image, toPageID: destination)
        precondition(otherBook.currentPage.photos.count == 1)
        precondition(otherBook.close())
        precondition(Export.fileName(for: book.displayName) != "Notebook")
        let first = book.currentPage
        precondition(first.paper == .blank && first.size == PageSize.a4Portrait)
        book.undoManager.groupsByEvent = false
        func step(_ body: () -> Void) {
            book.undoManager.beginUndoGrouping()
            body()
            book.undoManager.endUndoGrouping()
        }

        // A failed manifest update leaves the original page, default and history intact.
        let backup = root.appendingPathComponent("style-backup.json")
        try FileManager.default.moveItem(at: store.manifestURL, to: backup)
        book.selectPaper(.dotted)
        book.selectOrientation(.landscape)
        precondition(book.errorMessage != nil && book.currentPage === first)
        precondition(first.paper == .blank && book.newPageStyle == first.style && !book.undoManager.canUndo)
        try FileManager.default.moveItem(at: backup, to: store.manifestURL)
        book.errorMessage = nil

        // Paper: this page and pages added later; pages already there keep theirs.
        step { book.addPage() }
        let second = book.currentPage
        book.showPage(0)
        step { book.selectPaper(.lined) }
        precondition(first.paper == .lined && second.paper == .blank && book.newPageStyle.paper == .lined)
        func saved() throws -> NotebookManifest { try store.loadManifest() }
        do { let ok = try saved().style(of: first.id).paper == .lined; precondition(ok) }
        step { book.addPage() }
        let third = book.currentPage
        precondition(third.paper == .lined)
        do { let ok = try saved().style(of: third.id).paper == .lined; precondition(ok) }
        book.undoManager.undo()                     // the added page
        book.undoManager.undo()                     // the paper
        precondition(first.paper == .blank && book.newPageStyle.paper == .blank)
        do { let ok = try saved().style(of: first.id).paper == .blank; precondition(ok) }
        book.undoManager.redo()
        precondition(first.paper == .lined && book.newPageStyle.paper == .lined)

        // Orientation: an empty page turns; a page with writing stays, new pages turn.
        book.showPage(0)
        precondition(book.canChangeCurrentPageOrientation)
        step { book.selectOrientation(.landscape) }
        let turned = book.currentPage
        precondition(turned !== first && turned.size == PageSize.a4(.landscape) && turned.paper == .lined)
        book.showPage(1)
        precondition(book.currentPage.style != book.newPageStyle)
        step { book.useCurrentStyleForNewPages() }
        precondition(book.newPageStyle == second.style)
        book.undoManager.undo()
        precondition(book.newPageStyle == turned.style)
        book.showPage(0)
        let afterTurn = try saved()
        precondition(afterTurn.pages[0] == turned.id && afterTurn.size(of: turned.id) == PageSize.a4(.landscape))
        book.undoManager.undo()
        precondition(book.currentPage === first && first.size == PageSize.a4Portrait && book.newPageStyle.orientation == .portrait)
        step { book.addPhoto(image, toPageID: first.id) }
        precondition(!book.canChangeCurrentPageOrientation)
        step { book.selectOrientation(.landscape) }
        precondition(book.currentPage === first && book.newPageStyle.orientation == .landscape)
        step { book.addPage() }
        precondition(book.currentPage.size == PageSize.a4(.landscape))
        step { book.duplicatePage(first) }
        precondition(book.currentPage.size == PageSize.a4Portrait && book.currentPage.paper == .lined, "a copy keeps its page's style")

        // Export follows each page's orientation.
        let pdf = try await book.export(.pdf, wholeNotebook: true)
        let document = CGPDFDocument(CGDataProvider(data: pdf[0].data as CFData)!)!
        let boxes = (1...document.numberOfPages).map { document.page(at: $0)!.getBoxRect(.mediaBox).size }
        precondition(boxes.map { $0.width > $0.height } == book.pages.map { $0.size.width > $0.size.height })

        // Cover: saved, undoable, and shown in the library summary.
        step { book.selectCover(.forest) }
        precondition(book.cover == .forest)
        do { let ok = try saved().cover == .forest; precondition(ok) }
        book.undoManager.undo()
        precondition(book.cover == nil)
        do { let ok = try saved().cover == nil; precondition(ok) }
        book.undoManager.redo()
        precondition(book.close())
        let summary = try store.summary()
        precondition(summary.cover == .forest && summary.firstPaper == .lined && summary.name.isEmpty)

        // Reopened, everything is as it was left.
        let reopened = NotebookModel(store: store)
        precondition(reopened.pages.map(\.paper) == book.pages.map(\.paper))
        precondition(reopened.pages.map(\.size) == book.pages.map(\.size))
        precondition(reopened.newPageStyle == PageStyle(paper: .lined, orientation: .landscape) && reopened.cover == .forest)
        precondition(reopened.close())

        // Untitled quick notes never clash with each other.
        precondition(!LibraryNames.isTaken("", among: ["", "A"]) && LibraryNames.unique("", among: [""]) == "")
        print("PASS: paper, orientation and cover per page and for new pages, undo, export, old notebooks, quick notes")
    }
}

private extension NotebookModel {
    func export(_ format: Export.Format, wholeNotebook: Bool) async throws -> [ExportFile] {
        var files: [ExportFile] = []
        try await export(format, wholeNotebook: wholeNotebook, progress: { _, _ in }) { files.append($0) }
        return files
    }
}
