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
    /// The note at the bottom of the library after a change that took something out of
    /// view, with an Undo button.
    @Published var banner: LibraryBanner?
    /// Library changes that can be undone, newest last, and those undone that can be redone.
    /// Kept until Inkpad quits, or until something is removed from Recently Deleted for good.
    @Published private(set) var undoStack: [LibraryChange] = []
    @Published private(set) var redoStack: [LibraryChange] = []

    /// Stands for Recently Deleted in `path`.
    static let recentlyDeletedID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!

    let covers = LibraryCovers()
    private let store: LibraryStore
    private var openNotebookID: UUID?
    /// The tool and its settings, carried from one notebook to the next.
    private var lastSettings: ToolSettings?
    private static let lastOpenKey = "LastOpenNotebook"

    convenience init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.init(store: LibraryStore(root: support.appendingPathComponent("Notebooks", isDirectory: true),
                                       legacyDrawingURL: support.appendingPathComponent("drawing.pkdrawing")))
    }

    init(store: LibraryStore) {
        self.store = store
        do {
            let opened = try store.open()
            manifest = opened.manifest
            purgeExpired()
            for id in opened.manifest.notebookIDs + opened.manifest.deletedNotebookIDs { refreshSummary(id) }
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

    /// Recently Deleted, newest first.
    var deletedItems: [DeletedItem] { (manifest?.deleted ?? []).reversed() }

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
        isNameTaken(storedName(of: item), kind: item.kind, in: folder, excluding: item.id)
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    func name(of item: LibraryItem) -> String {
        switch item {
        case .notebook(let id): summaries[id]?.displayName ?? "Unreadable Notebook"
        case .folder(let folder): folder.name
        }
    }

    /// The stored name: empty for an untitled quick note. Name clashes are checked on this.
    func storedName(of item: LibraryItem) -> String {
        if case .notebook(let id) = item { return summaries[id]?.name ?? "" }
        return name(of: item)
    }

    /// Default name for a new notebook: today's date, numbered if the folder already has one.
    func newNotebookName(in folder: UUID?) -> String {
        LibraryNames.unique(Date().formatted(date: .abbreviated, time: .omitted), among: names(of: .notebook, in: folder))
    }

    func newFolderName(in folder: UUID?) -> String {
        LibraryNames.unique("New Folder", among: names(of: .folder, in: folder))
    }

    /// Makes sure a quick note's tile image is loaded: the cached first-page thumbnail if it's
    /// current, otherwise rendered from the page and cached for next time. Notebooks with a
    /// cover colour show that instead.
    func loadCover(_ id: UUID) {
        guard covers.image(for: id) == nil, let summary = summaries[id], summary.cover == nil,
              let first = summary.firstPage else { return }
        let notebook = store.notebookStore(id)
        if let data = notebook.loadThumbnail(first), let image = UIImage(data: data) {
            covers.set(image, for: id)
            return
        }
        let saved: (drawing: PKDrawing, photos: [PagePhoto])?
        do { saved = try notebook.loadPage(first) } catch { return }   // unreadable: no cover
        let image = PageThumbnails.render(pageSize: summary.pageSize, paper: summary.firstPaper, drawing: saved?.drawing ?? .init(),
                                          photos: saved?.photos ?? [])
        covers.set(image, for: id)
        // Only a cache: a page with no file yet gets no thumbnail file either.
        if saved != nil, let png = image.pngData() { try? notebook.saveThumbnail(first, png: png) }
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

    /// Creates a notebook with a cover at the end of a folder and opens it.
    func createNotebook(name: String, cover: CoverColor, style: PageStyle, in folder: UUID?) {
        let name = cleaned(name, default: newNotebookName(in: folder))
        guard !refuseTaken(name, kind: .notebook, in: folder) else { return }
        create(name: name, cover: cover, style: style, in: folder)
    }

    /// Quick notes have no cover and no name: blank portrait pages, opened straight away.
    func createQuickNote(in folder: UUID?) {
        create(name: "", cover: nil, style: PageStyle(paper: .blank, orientation: .portrait), in: folder)
    }

    private func create(name: String, cover: CoverColor?, style: PageStyle, in folder: UUID?) {
        var created: UUID?
        let done = change("The notebook could not be created.") { manifest in
            let id = try store.createNotebook(name: name, orientation: style.orientation, cover: cover, style: style,
                                              in: folder, library: &manifest)
            refreshSummary(id)
            created = id
        }
        if done, let created {
            record(.created(created, name: summaries[created]?.displayName ?? name))
            if let cover {
                let preferences = UserDefaults.standard
                preferences.set(cover.rawValue, forKey: "NewNotebookCover")
                preferences.set(style.orientation.rawValue, forKey: "NewNotebookOrientation")
                preferences.set(style.paper.rawValue, forKey: "NewNotebookPaper")
            }
            open(created)
        }
    }

    func createFolder(name: String, color: FolderColor, in folder: UUID?) {
        let name = cleaned(name, default: newFolderName(in: folder))
        guard !refuseTaken(name, kind: .folder, in: folder) else { return }
        var created: UUID?
        if change("The folder could not be created.", { manifest in
            created = try store.createFolder(name: name, color: color, in: folder, library: &manifest)
        }), let created {
            record(.created(created, name: name))
        }
    }

    func rename(_ item: LibraryItem, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let old = storedName(of: item)
        guard !name.isEmpty, name != old else { return }
        guard !refuseTaken(name, kind: item.kind, in: parent(of: item.id), excluding: item.id) else { return }
        if apply(.renamed(item, from: old, to: name), undoing: false) {
            record(.renamed(item, from: old, to: name))
        }
    }

    func recolor(_ folder: LibraryFolder, to color: FolderColor) {
        guard folder.color != color else { return }
        let change = LibraryChange.recolored(folder.id, from: folder.color, to: color)
        if apply(change, undoing: false) { record(change) }
    }

    func move(_ item: LibraryItem, to folder: UUID?) {
        guard !nameClashes(moving: item, to: folder) else {
            errorMessage = "“\(name(of: item))” could not be moved: the folder already has \(item.kind.article) with that name."
            return
        }
        guard let from = manifest?.location(of: item.id) else { return }
        let change = LibraryChange.moved(item.id, name: name(of: item), fromParent: from.parent, fromIndex: from.index, to: folder)
        if apply(change, undoing: false) {
            record(change)
            show("Moved “\(name(of: item))” to \(folderName(folder))")
        }
    }

    /// Moves an item to Recently Deleted.
    func delete(_ item: LibraryItem) {
        let change = LibraryChange.deleted(item.id, name: name(of: item))
        if apply(change, undoing: false) {
            record(change)
            show("Moved “\(name(of: item))” to Recently Deleted")
        }
    }

    /// Puts an item from Recently Deleted back where it was.
    func recover(_ id: UUID) {
        guard let deleted = manifest?.deleted, let index = deleted.firstIndex(where: { $0.item.id == id }) else { return }
        let entry = deleted[index]
        let name = name(of: entry.item)
        let change = LibraryChange.recovered(entry, index: index, notebookName: summaries[id]?.name)
        if apply(change, undoing: false) {
            record(change)
            show("Recovered “\(name)” to \(folderName(manifest?.parent(of: id)))")
        }
    }

    /// Removes an item from Recently Deleted for good. Can't be undone.
    func deleteNow(_ id: UUID) {
        purge("The item could not be deleted.") { $0.item.id == id }
    }

    /// Removes everything in Recently Deleted for good. Can't be undone.
    func emptyRecentlyDeleted() {
        purge("Recently Deleted could not be emptied.") { _ in true }
    }

    /// Removes what has been in Recently Deleted for 30 days. Run at launch and whenever
    /// Inkpad comes back to the foreground.
    func purgeExpired() {
        let now = Date()
        purge(nil) { $0.expires <= now }
    }

    func undo() {
        guard let change = undoStack.popLast() else { return }
        banner = nil
        if apply(change, undoing: true) { redoStack.append(change) } else { forgetHistory() }
    }

    func redo() {
        guard let change = redoStack.popLast() else { return }
        banner = nil
        if apply(change, undoing: false) { undoStack.append(change) } else { forgetHistory() }
    }

    private func record(_ change: LibraryChange) {
        banner = nil
        undoStack.append(change)
        redoStack.removeAll()
    }

    private func forgetHistory() {
        undoStack.removeAll()
        redoStack.removeAll()
    }

    private func show(_ text: String) { banner = LibraryBanner(text: text) }

    private func folderName(_ id: UUID?) -> String {
        id.flatMap { folder($0) }.map { "“\($0.name)”" } ?? "Notebooks"
    }

    /// Makes a change, or takes it back. Every change, its undo and its redo go through here.
    private func apply(_ change: LibraryChange, undoing: Bool) -> Bool {
        switch change {
        case .created(let id, _):
            // Taking back a creation keeps what may have been written in it: it goes to
            // Recently Deleted, and redo recovers it.
            return undoing ? trash(id) : untrash(id)
        case .deleted(let id, _):
            return undoing ? untrash(id) : trash(id)
        case .recovered(let entry, let index, let notebookName):
            guard undoing else { return untrash(entry.item.id) }
            return self.change("The recovery could not be undone.") { manifest in
                try store.undoRecovery(entry, at: index, notebookName: notebookName, library: &manifest)
                if case .notebook(let id) = entry.item { refreshSummary(id) }
            }
        case .renamed(let item, let from, let to):
            let name = undoing ? from : to
            return self.change("The name could not be changed.") { manifest in
                switch item {
                case .notebook(let id):
                    try store.notebookStore(id).rename(to: name)
                    if id == openNotebookID { openNotebook?.didRename(to: name) }
                    refreshSummary(id)
                case .folder(let folder):
                    try store.renameFolder(folder.id, to: name, library: &manifest)
                }
            }
        case .recolored(let id, let from, let to):
            return self.change("The colour could not be changed.") { manifest in
                try store.recolorFolder(id, to: undoing ? from : to, library: &manifest)
            }
        case .moved(let id, _, let fromParent, let fromIndex, let to):
            return self.change("The item could not be moved.") { manifest in
                if undoing {
                    try store.move(id, to: fromParent, at: fromIndex, library: &manifest)
                } else {
                    try store.move(id, to: to, library: &manifest)
                }
            }
        }
    }

    private func trash(_ id: UUID) -> Bool {
        change("The item could not be deleted.") { manifest in
            try store.trash(id, library: &manifest)
        }
    }

    private func untrash(_ id: UUID) -> Bool {
        change("The item could not be recovered.") { manifest in
            let notebooks = manifest.deletedItem(id)?.item.notebookIDs ?? []
            try store.recover(id, library: &manifest)
            // A recovered notebook may have been given a free name.
            for notebook in notebooks { refreshSummary(notebook) }
        }
    }

    /// Removes items from Recently Deleted for good, and forgets the undo history, which
    /// may refer to them. A nil `failure` fails silently (the automatic 30-day clean-up).
    private func purge(_ failure: String?, where shouldPurge: (DeletedItem) -> Bool) {
        guard var changed = manifest, changed.deleted.contains(where: shouldPurge) else { return }
        do {
            let purged = try store.purge(library: &changed, where: shouldPurge)
            manifest = changed
            for id in purged {
                summaries[id] = nil
                covers.set(nil, for: id)
            }
            forgetHistory()
            banner = nil
        } catch {
            if let failure { errorMessage = "\(failure) Please try again." }
        }
    }

    /// Runs a change on a copy of the library and keeps it only if it was saved. Afterwards,
    /// folders that are gone (deleted, for instance) are closed. False if it failed.
    @discardableResult
    private func change(_ failure: String, _ body: (inout LibraryManifest) throws -> Void) -> Bool {
        guard var changed = manifest else { return false }
        do {
            try body(&changed)
            manifest = changed
            updateFolderPath()
            return true
        } catch {
            errorMessage = "\(failure) Please try again."
            return false
        }
    }

    private func updateFolderPath() {
        guard let current = path.last, current != Self.recentlyDeletedID else { return }
        // Keep the deepest surviving folder visible, even if an ancestor moved.
        let visible = path.last { folder($0) != nil }
        let updated = visible.map { folderPath(to: $0) } ?? []
        if path != updated { path = updated }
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

/// One library change, with what's needed to take it back and make it again.
enum LibraryChange {
    case created(UUID, name: String)
    case deleted(UUID, name: String)
    case recovered(DeletedItem, index: Int, notebookName: String?)
    case renamed(LibraryItem, from: String, to: String)
    case recolored(UUID, from: FolderColor, to: FolderColor)
    case moved(UUID, name: String, fromParent: UUID?, fromIndex: Int, to: UUID?)
}

struct LibraryBanner: Identifiable, Equatable {
    let id = UUID()
    let text: String
}
