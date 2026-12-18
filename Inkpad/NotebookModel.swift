import Combine
import PencilKit
import SwiftUI

extension InkColor {
    var uiColor: UIColor {
        return switch self {
        case .black: .black
        case .blue: UIColor(red: 0.20, green: 0.40, blue: 0.74, alpha: 1)
        case .cyan: UIColor(red: 0.08, green: 0.64, blue: 0.78, alpha: 1)
        case .green: UIColor(red: 0.16, green: 0.45, blue: 0.33, alpha: 1)
        case .lightGreen: UIColor(red: 0.42, green: 0.76, blue: 0.28, alpha: 1)
        case .red: UIColor(red: 0.73, green: 0.32, blue: 0.27, alpha: 1)
        case .yellow: UIColor(red: 0.96, green: 0.75, blue: 0.20, alpha: 1)
        case .white: .white
        }
    }

    func uiColor(for tool: WritingTool) -> UIColor {
        guard tool == .marker else { return uiColor }
        return switch self {
        case .yellow: UIColor(red: 1.0, green: 0.82, blue: 0.12, alpha: 1)
        case .red: UIColor(red: 0.96, green: 0.32, blue: 0.34, alpha: 1)
        case .blue: UIColor(red: 0.26, green: 0.60, blue: 0.96, alpha: 1)
        case .green: UIColor(red: 0.25, green: 0.78, blue: 0.47, alpha: 1)
        default: uiColor
        }
    }
}

/// The notebook level: tool and settings, toolbar state, the page list, the one undo
/// history shared by every page, and saving. Editing itself lives in `PageModel`.
@MainActor
final class NotebookModel: NSObject, ObservableObject, UIPencilInteractionDelegate, PageModelHost {
    enum OptionStrip { case tools, colors, widths, eraser, clearPage, export, style }

    @Published private(set) var settings = ToolSettings()
    @Published var openStrip: OptionStrip?
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    @Published var errorMessage: String?
    @Published private(set) var pages: [PageModel] = []
    @Published private(set) var currentPageIndex = 0
    /// The cover colour; nil for a quick note.
    @Published private(set) var cover: CoverColor?
    /// The paper and orientation a new page gets: the ones last chosen.
    @Published private(set) var newPageStyle = PageStyle(paper: .squared, orientation: .portrait)

    /// One snapshot history for page edits and page operations across the notebook.
    let undoManager = UndoManager()
    let thumbnails = PageThumbnails()
    /// The name from notebook.json. Renaming happens in the library, while the notebook is closed.
    private(set) var name = ""
    private(set) var created = Date()
    /// The name, or for an untitled quick note when it was created.
    var displayName: String { LibraryNames.display(name, created: created) }
    /// Nil when the notebook could not be opened; then nothing is ever saved over it.
    private var store: NotebookStore?
    private var isClosed = false
    private var dirtyPages: Set<UUID> = []
    /// Pages edited by the undo or redo step being run; nil outside of one.
    private var pagesChangedByStep: Set<UUID>?
    private var saveTask: Task<Void, Never>?
    private let saveFailedMessage = "Your drawing could not be saved. Keep Inkpad open and try again."
    private let returnAfterEraseKey = "ReturnToWritingAfterErase"

    var currentPage: PageModel { pages[currentPageIndex] }
    var mode: CanvasMode { settings.activeMode }
    var writingTool: WritingTool { settings.lastWritingTool }
    var penTool: WritingTool { settings.lastPenTool }
    var writingSelection: ToolSettings.WritingSelection { settings.selection(for: writingTool) }
    var returnToWritingAfterErase: Bool { settings.returnToWritingAfterErase }
    var usesCustomClassicEraser: Bool { settings.eraserKind == .classic && settings.classicWidthIndex == 2 }

    /// Opens a notebook package. If it can't be read, shows one locked page and never saves,
    /// so nothing replaces what is on disk. `settings` carries the tool over from the last notebook.
    init(store: NotebookStore, settings: ToolSettings? = nil) {
        super.init()
        if let settings { self.settings = settings }
        self.settings.returnToWritingAfterErase = UserDefaults.standard.object(forKey: returnAfterEraseKey) as? Bool ?? true

        do {
            var manifest = try store.loadManifest()
            if manifest.pages.isEmpty {
                manifest.pages = [UUID()]
                try store.saveManifest(manifest)
            }
            self.store = store
            name = manifest.name
            created = manifest.created
            cover = manifest.cover
            newPageStyle = manifest.styleForNewPages
            pages = manifest.pages.map { id in
                let page = PageModel(id: id, size: manifest.size(of: id), paper: manifest.style(of: id).paper,
                                     undoManager: undoManager)
                attach(page)
                return page
            }
        } catch {
            let page = PageModel(size: PageSize.a4Portrait, undoManager: undoManager)
            attach(page)
            page.markUnreadable()
            pages = [page]
            errorMessage = "Your notebook could not be opened. Inkpad will not replace it."
        }
        maintainLivePages()
        updateUndoState()
    }

    /// Saves and lets go of the history only when the notebook can be closed.
    @discardableResult
    func close() -> Bool {
        guard saveNow() else { return false }
        isClosed = true
        openStrip = nil
        undoManager.removeAllActions()
        return true
    }

    private func attach(_ page: PageModel) {
        page.host = self
    }

    // MARK: Tools

    /// The pen button: switches to the last pen; tapped again, opens the pen choice.
    func tapPen() {
        let isCurrent = mode == .writing(penTool)
        settings.activateWriting(penTool)
        setTool()
        openStrip = isCurrent ? (openStrip == .tools ? nil : .tools) : nil
    }

    /// The marker button: switches to the marker; tapped again, opens its colors.
    func tapMarker() {
        let isCurrent = mode == .writing(.marker)
        settings.activateWriting(.marker)
        setTool()
        openStrip = isCurrent ? (openStrip == .colors ? nil : .colors) : nil
    }

    func selectWritingTool(_ tool: WritingTool) {
        settings.activateWriting(tool)
        setTool()
        openStrip = nil
    }

    func tapEraser() {
        let isCurrent = mode == .eraser
        settings.activateEraser()
        setTool()
        openStrip = isCurrent ? (openStrip == .eraser ? nil : .eraser) : nil
    }

    func selectLasso() {
        settings.activateLasso()
        setTool()
        openStrip = nil
    }

    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
        togglePencilEraser()
    }

    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        togglePencilEraser()
    }

    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
        guard squeeze.phase == .ended else { return }
        togglePencilEraser()
    }

    private func togglePencilEraser() {
        settings.togglePencilEraser()
        setTool()
        openStrip = nil
    }

    func selectColor(_ color: InkColor) {
        guard settings.isColorAvailable(color) else { return }
        settings.selectColor(color, for: writingTool)
        settings.activateWriting(writingTool)
        setTool()
        openStrip = nil
    }

    func selectWidth(_ index: Int) {
        guard settings.isWidthAvailable else { return }
        if mode == .eraser {
            if settings.eraserKind == .classic { settings.selectClassicWidth(index) }
            else { settings.selectDeleteLineWidth(index) }
        } else {
            settings.selectWidth(index, for: writingTool)
        }
        setTool()
        openStrip = nil
    }

    func selectEraserKind(_ kind: EraserKind) {
        settings.eraserKind = kind
        setTool()
        openStrip = nil
    }

    func toggleStrip(_ strip: OptionStrip) {
        if strip == .clearPage && !currentPage.canClear { return }
        if strip == .colors && !settings.isColorAvailable(writingSelection.color) { return }
        if strip == .widths && !settings.isWidthAvailable { return }
        openStrip = openStrip == strip ? nil : strip
    }

    func setReturnToWritingAfterErase(_ enabled: Bool) {
        settings.returnToWritingAfterErase = enabled
        UserDefaults.standard.set(enabled, forKey: returnAfterEraseKey)
    }

    /// Applies the current tool to every page canvas, so switching pages keeps the tool.
    private func setTool() {
        if mode != .lasso { for page in pages { page.clearSelection() } }
        let configuration = toolConfiguration
        for page in pages where page.isCanvasLoaded { page.apply(configuration) }
    }

    private var toolConfiguration: CanvasToolConfiguration {
        let drawing = mode != .lasso && !(mode == .eraser && (settings.eraserKind == .deleteLine || usesCustomClassicEraser))
        var tool: PKTool?
        switch mode {
        case .writing(let writing):
            let selection = settings.selection(for: writing)
            tool = PKInkingTool(writing.inkType, color: selection.color.uiColor(for: writing), width: writing.widths[selection.widthIndex])
        case .eraser:
            tool = settings.eraserKind == .deleteLine || usesCustomClassicEraser
                ? PKEraserTool(.vector)
                : PKEraserTool(.fixedWidthBitmap, width: settings.classicWidths[settings.classicWidthIndex])
        case .lasso:
            tool = nil
        }
        return CanvasToolConfiguration(tool: tool, drawingEnabled: drawing)
    }

    /// After one eraser stroke, optionally return to the last writing tool.
    private func didEndUsingTool() {
        let prior = mode
        settings.didEndUsingTool()
        if mode != prior { setTool() }
    }

    // MARK: Pages

    /// The page strip settled on another page (a swipe, or after adding a page).
    func showPage(_ index: Int) {
        guard pages.indices.contains(index), index != currentPageIndex else { return }
        currentPage.clearSelection()
        openStrip = nil
        currentPageIndex = index
        maintainLivePages()
    }

    /// Appends an empty page and shows it. The page gets a file on its first save.
    /// Undoable like any other edit, as are all page operations below.
    func addPage() {
        insertNewPage(at: pages.count)
    }

    /// Inserts an empty page at `index` and shows it.
    func insertNewPage(at index: Int) {
        guard store != nil, !pages.isEmpty else { return }
        insert(makePage(), at: index)
    }

    /// Inserts a copy of a page (ink, photos and paper) after it and shows the copy.
    func duplicatePage(_ page: PageModel) {
        guard store != nil, !page.hasUnreadableDrawing, let index = pages.firstIndex(where: { $0 === page }) else { return }
        guard let content = contentForPage(page), !page.hasUnreadableDrawing else { return }
        let copy = makePage(style: page.style) { copy in
            copy.load(drawing: PKDrawing(strokes: SelectionStrokeIdentity.refreshed(content.drawing.strokes)),
                      photos: content.photos.map { PagePhoto(id: UUID(), image: $0.image, frame: $0.frame, imageData: $0.imageData) })
        }
        insert(copy, at: index + 1)
    }

    /// Deletes a page. The last page of a notebook can't be deleted.
    func deletePage(_ page: PageModel) {
        guard store != nil, contentForPage(page) != nil, !page.hasUnreadableDrawing else { return }
        remove(page)
    }

    var canDeletePages: Bool { store != nil && pages.count > 1 }

    /// False when the notebook, or one of its pages, could not be opened.
    var canExport: Bool { store != nil && !pages.contains(where: \.hasUnreadableDrawing) }

    /// False when the notebook, or the page on screen, could not be opened.
    var canExportCurrentPage: Bool { store != nil && !currentPage.hasUnreadableDrawing }

    /// Moves a page to `destination`, its index once moved. The page on screen stays on screen.
    func movePage(from source: Int, to destination: Int) {
        guard store != nil, pages.indices.contains(source), pages.indices.contains(destination), source != destination
        else { return }
        let shown = currentPage
        var reordered = pages
        reordered.insert(reordered.remove(at: source), at: destination)
        guard saveOrder(reordered.map(\.id)) else { return }
        undoManager.registerUndo(withTarget: self) { notebook in notebook.movePage(from: destination, to: source) }
        pages = reordered
        currentPageIndex = pages.firstIndex { $0 === shown } ?? 0
        maintainLivePages()
        updateUndoStateSoon()
    }

    /// A new page for this notebook, with content loaded before it starts reporting edits.
    /// It gets the paper and orientation last chosen, unless `style` says otherwise.
    private func makePage(style: PageStyle? = nil, loading content: (PageModel) -> Void = { _ in }) -> PageModel {
        let style = style ?? newPageStyle
        let page = PageModel(size: style.size, paper: style.paper, undoManager: undoManager)
        attach(page)
        content(page)
        page.activate()
        return page
    }

    /// Puts a page into the notebook at `index` and shows it, registering its removal as
    /// the undo step. Also how undo brings back a removed page.
    private func insert(_ page: PageModel, at index: Int) {
        let index = min(max(index, 0), pages.count)
        var order = pages.map(\.id)
        order.insert(page.id, at: index)
        guard saveOrder(order, styles: [page.id: page.style]) else { return }
        undoManager.registerUndo(withTarget: self) { notebook in notebook.remove(page) }
        currentPage.clearSelection()
        openStrip = nil
        pages.insert(page, at: index)
        currentPageIndex = index
        // A copy, or a page brought back by redo, has no file yet; save it.
        if page.hasInk || !page.photos.isEmpty { dirtyPages.insert(page.id) }
        if let content = contentForPage(page) { thumbnails.set(PageThumbnails.render(pageSize: page.size, paper: page.paper, drawing: content.drawing, photos: content.photos), for: page.id) }
        maintainLivePages()
        updateUndoStateSoon()
        scheduleSave()
    }

    /// Takes a page out of the notebook, registering its return as the undo step. The page
    /// stays in memory for redo; its file is deleted.
    private func remove(_ page: PageModel) {
        guard !page.hasUnreadableDrawing, pages.count > 1,
              let index = pages.firstIndex(where: { $0 === page }) else { return }
        guard let content = contentForPage(page) else { return }
        var order = pages.map(\.id)
        order.remove(at: index)
        guard saveOrder(order) else { return }
        page.load(drawing: content.drawing, photos: content.photos)
        page.clearSelection()
        page.evict(retainingContent: true)
        undoManager.registerUndo(withTarget: self) { notebook in notebook.insert(page, at: index) }
        let shown = currentPage
        openStrip = nil
        pages.remove(at: index)
        dirtyPages.remove(page.id)
        thumbnails.remove(page.id)
        try? store?.deletePage(page.id)
        // Keep showing the same page, or the one before the removed page if it was shown.
        currentPageIndex = pages.firstIndex(where: { $0 === shown }) ?? max(0, index - 1)
        maintainLivePages()
        updateUndoStateSoon()
    }

    /// Writes a new page order to notebook.json, with the styles of pages new to it.
    /// False (with a message) if that failed.
    private func saveOrder(_ order: [UUID], styles: [UUID: PageStyle] = [:]) -> Bool {
        saveManifest("The page change could not be saved.") { $0.setPages(order, styles: styles) }
    }

    /// Changes notebook.json. False (with a message) if that failed.
    private func saveManifest(_ failure: String, _ change: (inout NotebookManifest) -> Void) -> Bool {
        do {
            guard let store else { return false }
            var manifest = try store.loadManifest()
            change(&manifest)
            try store.saveManifest(manifest)
            return true
        } catch {
            errorMessage = "\(failure) Keep Inkpad open and try again."
            return false
        }
    }

    // MARK: Style

    /// Whether the page on screen can still turn: only while nothing is on it, since ink
    /// and photos are placed in its coordinates.
    var canChangeCurrentPageOrientation: Bool {
        guard store != nil, !currentPage.hasUnreadableDrawing, let content = contentForPage(currentPage) else { return false }
        return content.drawing.strokes.isEmpty && content.photos.isEmpty
    }

    /// Gives the page on screen this paper, and every page added from now on.
    func selectPaper(_ paper: PaperStyle) {
        guard store != nil, !currentPage.hasUnreadableDrawing else { return }
        setPaper(paper, of: currentPage)
        setNewPageStyle(PageStyle(paper: paper, orientation: newPageStyle.orientation))
    }

    /// Turns every page added from now on, and the page on screen if it is still empty.
    func selectOrientation(_ orientation: PageOrientation) {
        guard store != nil, !currentPage.hasUnreadableDrawing else { return }
        setNewPageStyle(PageStyle(paper: newPageStyle.paper, orientation: orientation))
        let page = currentPage
        if page.style.orientation != orientation, canChangeCurrentPageOrientation {
            let turned = makePage(style: PageStyle(paper: page.paper, orientation: orientation))
            replace(page, with: turned)
        }
    }

    /// Sets the cover colour; nil makes the notebook a quick note.
    func selectCover(_ cover: CoverColor?) {
        guard store != nil, cover != self.cover else { return }
        let old = self.cover
        guard saveManifest("The cover could not be changed.", { $0.cover = cover }) else { return }
        undoManager.registerUndo(withTarget: self) { notebook in notebook.selectCover(old) }
        self.cover = cover
        updateUndoStateSoon()
    }

    private func setPaper(_ paper: PaperStyle, of page: PageModel) {
        guard page.paper != paper, pages.contains(where: { $0 === page }) else { return }
        let old = page.paper
        var style = page.style
        style.paper = paper
        guard saveManifest("The paper could not be changed.", { $0.setPages($0.pages, styles: [page.id: style]) }) else { return }
        undoManager.registerUndo(withTarget: self) { notebook in notebook.setPaper(old, of: page) }
        page.paper = paper
        pagesChangedByStep?.insert(page.id)
        if let store, !dirtyPages.contains(page.id) { refreshThumbnail(page, in: store) }
        else if let content = contentForPage(page) {
            thumbnails.set(PageThumbnails.render(pageSize: page.size, paper: paper, drawing: content.drawing, photos: content.photos), for: page.id)
        }
        updateUndoStateSoon()
    }

    private func setNewPageStyle(_ style: PageStyle) {
        guard style != newPageStyle else { return }
        let old = newPageStyle
        guard saveManifest("The paper could not be changed.", { $0.newPageStyle = style }) else { return }
        undoManager.registerUndo(withTarget: self) { notebook in notebook.setNewPageStyle(old) }
        newPageStyle = style
    }

    /// Swaps an empty page for another in the same place, to turn it. Undo swaps it back.
    private func replace(_ old: PageModel, with new: PageModel) {
        guard let index = pages.firstIndex(where: { $0 === old }) else { return }
        var order = pages.map(\.id)
        order[index] = new.id
        guard saveOrder(order, styles: [new.id: new.style]) else { return }
        undoManager.registerUndo(withTarget: self) { notebook in notebook.replace(new, with: old) }
        let shown = currentPage
        old.clearSelection()
        old.evict()
        new.activate()
        pages[index] = new
        dirtyPages.remove(old.id)
        thumbnails.remove(old.id)
        try? store?.deletePage(old.id)
        pagesChangedByStep?.insert(new.id)
        if shown === old { currentPageIndex = index }
        maintainLivePages()
        updateUndoStateSoon()
    }

    /// Called by the page strip when fingers start to navigate.
    func didBeginNavigating() {
        if openStrip != nil { openStrip = nil }
    }

    // MARK: Page actions that touch notebook state

    func clearPage() {
        openStrip = nil
        currentPage.clear()
    }

    func paste(at point: CGPoint, on page: PageModel) {
        do { try page.paste(at: point) }
        catch { errorMessage = error.localizedDescription }
    }

    /// Applies a picker result to the page that was shown when the photo was chosen.
    /// A removed page or closed notebook must not receive a late result.
    func addPhoto(_ image: UIImage, toPageID pageID: UUID) {
        guard !isClosed, store != nil,
              let page = pages.first(where: { $0.id == pageID }),
              !page.hasUnreadableDrawing else { return }
        _ = page.canvas
        guard !page.hasUnreadableDrawing else { return }
        page.addPhoto(image)
        if page === currentPage { selectLasso() }
        else { page.clearSelection() }
    }

    func eraseLines(along path: [CGPoint], on page: PageModel) {
        page.eraseLines(along: path, radius: settings.deleteLineWidths[settings.deleteLineWidthIndex] / 2)
        didEndUsingTool()
    }

    func eraseClassic(along points: [CGPoint], on page: PageModel) {
        guard !page.hasUnreadableDrawing else { return }
        page.eraseClassic(along: points, radius: settings.classicWidths[settings.classicWidthIndex] / 2)
        didEndUsingTool()
    }

    // MARK: Undo

    func undo() {
        openStrip = nil
        guard canUndo else { return }
        stepThroughHistory { undoManager.undo() }
    }

    func redo() {
        openStrip = nil
        guard canRedo else { return }
        stepThroughHistory { undoManager.redo() }
    }

    /// Runs one undo or redo step and shows the page it changed, if that's another page.
    ///
    /// The step's page is found by watching which page reports an edit, since PencilKit's
    /// stroke steps don't say which canvas they belong to. Edits are collected until the
    /// next run loop pass, in case PencilKit reports the change late.
    private func stepThroughHistory(_ step: () -> Void) {
        pagesChangedByStep = []
        step()
        // Steps restore their own selection; only the lasso shows one.
        if mode != .lasso { for page in pages { page.clearSelection() } }
        DispatchQueue.main.async { [weak self] in
            guard let self, let changed = self.pagesChangedByStep else { return }
            self.pagesChangedByStep = nil
            self.updateUndoState()
            if !changed.contains(self.currentPage.id),
               let index = self.pages.firstIndex(where: { changed.contains($0.id) }) {
                self.showPage(index)
            }
        }
        scheduleSave()
    }

    private func updateUndoStateSoon() {
        DispatchQueue.main.async { [weak self] in self?.updateUndoState() }
    }

    private func updateUndoState() {
        if canUndo != undoManager.canUndo { canUndo = undoManager.canUndo }
        if canRedo != undoManager.canRedo { canRedo = undoManager.canRedo }
        for page in pages where page.isCanvasLoaded { page.refreshInkState() }
    }

    // MARK: PageModelHost

    func pageDidEdit(_ page: PageModel) {
        pagesChangedByStep?.insert(page.id)
        dirtyPages.insert(page.id)
        updateUndoStateSoon()
        scheduleSave()
    }

    func pageDidBeginUsingTool(_ page: PageModel) {
        if openStrip != nil { openStrip = nil }
    }

    func pageDidEndUsingTool(_ page: PageModel) {
        guard mode == .eraser else { return }
        didEndUsingTool()
    }

    func shapeSnapPointSize(for page: PageModel) -> CGFloat? {
        guard case .writing(let tool) = mode, let sizes = tool.shapePointSizes else { return nil }
        return sizes[settings.selection(for: tool).widthIndex]
    }

    // MARK: Saving

    /// Writes only the pages that changed since the last save.
    @discardableResult
    func saveNow() -> Bool {
        saveTask?.cancel()
        saveTask = nil
        guard let store else { return true }
        var failed = false
        for page in pages where dirtyPages.contains(page.id) && !page.hasUnreadableDrawing {
            do {
                guard let content = contentForPage(page) else { failed = true; continue }
                try store.savePage(page.id, drawing: content.drawing, photos: content.photos)
                dirtyPages.remove(page.id)
                refreshThumbnail(page, in: store)
            } catch {
                failed = true
            }
        }
        if failed { errorMessage = saveFailedMessage }
        else if errorMessage == saveFailedMessage { errorMessage = nil }
        if !failed { maintainLivePages() }
        return !failed
    }

    // MARK: Thumbnails

    /// Makes sure the page has a thumbnail: the cached one if it's current, otherwise a
    /// new rendering (saved to the cache only once the page itself is saved).
    func loadThumbnail(for page: PageModel) {
        guard thumbnails.image(for: page.id) == nil else { return }
        if !dirtyPages.contains(page.id), let store, let data = store.loadThumbnail(page.id),
           let image = UIImage(data: data) {
            thumbnails.set(image, for: page.id)
        } else if let store, !dirtyPages.contains(page.id) {
            refreshThumbnail(page, in: store)
        } else {
            if let content = contentForPage(page) { thumbnails.set(PageThumbnails.render(pageSize: page.size, paper: page.paper, drawing: content.drawing, photos: content.photos), for: page.id) }
        }
    }

    private func refreshThumbnail(_ page: PageModel, in store: NotebookStore) {
        guard let content = contentForPage(page) else { return }
        let image = PageThumbnails.render(pageSize: page.size, paper: page.paper, drawing: content.drawing, photos: content.photos)
        thumbnails.set(image, for: page.id)
        // Only a cache: if writing fails, it is rendered again next time.
        if let png = image.pngData() { try? store.saveThumbnail(page.id, png: png) }
    }

    func contentForPage(_ page: PageModel) -> (drawing: PKDrawing, photos: [PagePhoto])? {
        if page.isCanvasLoaded { return (page.drawing, page.photos) }
        if let content = page.unloadedContent { return content }
        guard let store else { return nil }
        do { return try store.loadPage(page.id) ?? (PKDrawing(), []) }
        catch {
            page.markUnreadable()
            errorMessage = "A saved page could not be opened. Inkpad will not replace it."
            return nil
        }
    }

    func configureCanvas(for page: PageModel) {
        page.apply(toolConfiguration)
    }

    private func maintainLivePages() {
        guard !pages.isEmpty else { return }
        for (index, page) in pages.enumerated() where abs(index - currentPageIndex) <= 1 {
            guard !page.isCanvasLoaded else { continue }
            _ = page.canvas
        }
        for (index, page) in pages.enumerated() where abs(index - currentPageIndex) > 1 && page.isCanvasLoaded && !dirtyPages.contains(page.id) {
            page.evict()
        }
    }

    private func scheduleSave() {
        guard store != nil else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }
}
