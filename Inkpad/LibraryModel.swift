import PencilKit
import SwiftUI
import UIKit

/// First-page covers for the library, kept in memory. A separate object, so only the
/// tiles redraw when one arrives.
@MainActor
final class LibraryCovers: ObservableObject {
    @Published private(set) var images: [UUID: UIImage] = [:]

    func image(for notebook: UUID) -> UIImage? { images[notebook] }
    func set(_ image: UIImage?, for notebook: UUID) { images[notebook] = image }
}

/// The library screen's state: folders and notebooks, and which notebook is open.
@MainActor
final class LibraryModel: ObservableObject {
    /// Nil when `library.json` couldn't be read; then the library shows nothing and never writes.
    @Published private(set) var manifest: LibraryManifest?
    @Published private(set) var summaries: [UUID: NotebookSummary] = [:]
    @Published private(set) var openNotebook: NotebookModel?
    /// The folders the library screen has open, outermost first. Kept here so closing a
    /// notebook returns to the folder it was opened from.
    @Published var path: [UUID] = []
    @Published var errorMessage: String?

    let covers = LibraryCovers()
    private let store: LibraryStore
    private var openNotebookID: UUID?
    /// The tool and its settings, carried from one notebook to the next.
    private var lastSettings: ToolSettings?
    private static let lastOpenKey = "LastOpenNotebook"

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        store = LibraryStore(root: support.appendingPathComponent("Notebooks", isDirectory: true),
                             legacyDrawingURL: support.appendingPathComponent("drawing.pkdrawing"))
        do {
            let opened = try store.open()
            manifest = opened.manifest
            for id in opened.manifest.notebookIDs { refreshSummary(id) }
            // The first launch goes straight into the migrated drawing; later launches
            // reopen the notebook that was open when Inkpad quit.
            let last = opened.migrated ?? UserDefaults.standard.string(forKey: Self.lastOpenKey).flatMap(UUID.init)
            if let last, opened.manifest.notebookIDs.contains(last) {
                if let parent = opened.manifest.parent(of: last) { path = folderPath(to: parent) }
                open(last)
            }
        } catch {
            errorMessage = "Your library could not be opened. Inkpad will not replace it."
        }
    }

    // MARK: Reading

    func items(in folder: UUID?) -> [LibraryItem] { manifest?.items(in: folder) ?? [] }

    func folder(_ id: UUID) -> LibraryFolder? { manifest?.folder(id) }

    var allFolders: [(folder: LibraryFolder, depth: Int)] { manifest?.allFolders ?? [] }

    func parent(of id: UUID) -> UUID? { manifest?.parent(of: id) }

    func canMove(_ id: UUID, to folder: UUID?) -> Bool { manifest?.canMove(id, to: folder) ?? false }

    /// Names used by items of one kind directly in a folder, leaving out `excluding`.
    /// Folders and notebooks don't clash with each other, only with their own kind.
    func names(of kind: LibraryItem.NameKind, in folder: UUID?, excluding: UUID? = nil) -> [String] {
        items(in: folder).compactMap { item in
            guard item.id != excluding, item.kind == kind else { return nil }
            switch item {
            case .notebook(let id): return summaries[id]?.name
            case .folder(let folder): return folder.name
            }
        }
    }

    func isNameTaken(_ name: String, kind: LibraryItem.NameKind, in folder: UUID?, excluding: UUID? = nil) -> Bool {
        LibraryNames.isTaken(name, among: names(of: kind, in: folder, excluding: excluding))
    }

    /// Whether the destination already holds an item of the same kind with this item's name.
    func nameClashes(moving item: LibraryItem, to folder: UUID?) -> Bool {
        isNameTaken(name(of: item), kind: item.kind, in: folder, excluding: item.id)
    }

    func name(of item: LibraryItem) -> String {
        switch item {
        case .notebook(let id): summaries[id]?.name ?? "Unreadable Notebook"
        case .folder(let folder): folder.name
        }
    }

    /// Default name for a new notebook: today's date, numbered if the folder already has one.
    func newNotebookName(in folder: UUID?) -> String {
        LibraryNames.unique(Date().formatted(date: .abbreviated, time: .omitted), among: names(of: .notebook, in: folder))
    }

    func newFolderName(in folder: UUID?) -> String {
        LibraryNames.unique("New Folder", among: names(of: .folder, in: folder))
    }

    /// Makes sure the notebook's cover is loaded: the cached first-page thumbnail if it's
    /// current, otherwise rendered from the page and cached for next time.
    func loadCover(_ id: UUID) {
        guard covers.image(for: id) == nil, let summary = summaries[id], let first = summary.firstPage else { return }
        let notebook = store.notebookStore(id)
        if let data = notebook.loadThumbnail(first), let image = UIImage(data: data) {
            covers.set(image, for: id)
            return
        }
        let saved: (drawing: PKDrawing, photos: [PagePhoto])?
        do { saved = try notebook.loadPage(first) } catch { return }   // unreadable: no cover
        let image = PageThumbnails.render(pageSize: summary.pageSize, drawing: saved?.drawing ?? .init(),
                                          photos: saved?.photos ?? [])
        covers.set(image, for: id)
        // Only a cache: a page with no file yet gets no thumbnail file either.
        if saved != nil, let png = image.pngData() { try? notebook.saveThumbnail(first, png: png) }
    }

    /// A closed notebook as a PDF, loading its pages from disk one at a time.
    func exportPDF(_ id: UUID) throws -> PDFFile {
        let notebook = store.notebookStore(id)
        let manifest = try notebook.loadManifest()
        return try PDFExport.make(name: manifest.name, pageSize: manifest.pageSize, pageCount: manifest.pages.count) { index in
            let saved = try notebook.loadPage(manifest.pages[index])
            return (saved?.drawing ?? PKDrawing(), saved?.photos ?? [])
        }
    }

    private func refreshSummary(_ id: UUID) {
        summaries[id] = try? store.notebookStore(id).summary()
    }

    private func folderPath(to folder: UUID) -> [UUID] {
        var path = [folder]
        while let parent = manifest?.parent(of: path[0]) { path.insert(parent, at: 0) }
        return path
    }

    // MARK: Opening

    func open(_ id: UUID) {
        guard openNotebook == nil else { return }
        openNotebookID = id
        openNotebook = NotebookModel(store: store.notebookStore(id), settings: lastSettings)
        UserDefaults.standard.set(id.uuidString, forKey: Self.lastOpenKey)
    }

    /// Saves the open notebook and returns to the library.
    func closeNotebook() {
        guard let notebook = openNotebook else { return }
        guard notebook.close() else { return }
        lastSettings = notebook.settings
        if let id = openNotebookID {
            refreshSummary(id)
            covers.set(nil, for: id)
        }
        openNotebook = nil
        openNotebookID = nil
        UserDefaults.standard.removeObject(forKey: Self.lastOpenKey)
    }

    func saveOpenNotebook() { openNotebook?.saveNow() }

    // MARK: Changes

    /// Creates a notebook at the end of a folder and opens it.
    func createNotebook(name: String, orientation: PageOrientation, in folder: UUID?) {
        let name = cleaned(name, default: newNotebookName(in: folder))
        guard !refuseTaken(name, kind: .notebook, in: folder) else { return }
        change("The notebook could not be created.") { manifest in
            let id = try store.createNotebook(name: name, orientation: orientation,
                                              in: folder, library: &manifest)
            refreshSummary(id)
            return { self.open(id) }
        }
    }

    func createFolder(name: String, in folder: UUID?) {
        let name = cleaned(name, default: newFolderName(in: folder))
        guard !refuseTaken(name, kind: .folder, in: folder) else { return }
        change("The folder could not be created.") { manifest in
            _ = try store.createFolder(name: name, in: folder, library: &manifest)
            return nil
        }
    }

    func rename(_ item: LibraryItem, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        guard !refuseTaken(name, kind: item.kind, in: parent(of: item.id), excluding: item.id) else { return }
        change("The name could not be changed.") { manifest in
            switch item {
            case .notebook(let id):
                try store.notebookStore(id).rename(to: name)
                refreshSummary(id)
            case .folder(let folder):
                try store.renameFolder(folder.id, to: name, library: &manifest)
            }
            return nil
        }
    }

    func move(_ item: LibraryItem, to folder: UUID?) {
        guard !nameClashes(moving: item, to: folder) else {
            errorMessage = "“\(name(of: item))” could not be moved: the folder already has \(item.kind.article) with that name."
            return
        }
        change("The item could not be moved.") { manifest in
            try store.move(item.id, to: folder, library: &manifest)
            return nil
        }
    }

    func delete(_ item: LibraryItem) {
        change("The item could not be deleted.") { manifest in
            try store.delete(item.id, library: &manifest)
            for id in item.notebookIDs {
                summaries[id] = nil
                covers.set(nil, for: id)
            }
            if case .folder(let folder) = item, let index = path.firstIndex(of: folder.id) {
                path.removeSubrange(index...)
            }
            return nil
        }
    }

    /// Runs a change on a copy of the library and keeps it only if it was saved.
    /// The change may return something to do once the library is updated.
    private func change(_ failure: String, _ body: (inout LibraryManifest) throws -> (() -> Void)?) {
        guard var changed = manifest else { return }
        do {
            let after = try body(&changed)
            manifest = changed
            after?()
        } catch {
            errorMessage = "\(failure) Please try again."
        }
    }

    /// Shows an error and returns true if the name is already used there.
    private func refuseTaken(_ name: String, kind: LibraryItem.NameKind, in folder: UUID?, excluding: UUID? = nil) -> Bool {
        guard isNameTaken(name, kind: kind, in: folder, excluding: excluding) else { return false }
        errorMessage = "There is already \(kind.article) named “\(name)” here. Please choose a different name."
        return true
    }

    private func cleaned(_ name: String, default fallback: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : trimmed
    }
}

extension LibraryItem {
    enum NameKind {
        case folder, notebook

        var article: String { self == .folder ? "a folder" : "a notebook" }
    }

    var kind: NameKind {
        if case .folder = self { .folder } else { .notebook }
    }
}
