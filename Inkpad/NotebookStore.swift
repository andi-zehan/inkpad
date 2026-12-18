import Foundation
import PencilKit

enum PageOrientation: String, Codable {
    case portrait, landscape
}

enum PageSize {
    /// A4 (1 : √2) at the width of the original single canvas, so the old drawing becomes
    /// page 1 without scaling, and a fit page is never enlarged on any iPad screen.
    static let a4Portrait = CGSize(width: 1600, height: 2263)

    static func a4(_ orientation: PageOrientation) -> CGSize {
        switch orientation {
        case .portrait: a4Portrait
        case .landscape: CGSize(width: a4Portrait.height, height: a4Portrait.width)
        }
    }
}

/// The ruling printed on a page.
enum PaperStyle: String, Codable, CaseIterable {
    case squared, lined, dotted, blank
}

/// A notebook's cover colour. A notebook without one is a quick note.
enum CoverColor: String, Codable, CaseIterable {
    case charcoal, navy, forest, burgundy, ochre, sand
}

/// One page's paper and orientation. Pages are always A4.
struct PageStyle: Codable, Equatable {
    var paper: PaperStyle
    var orientation: PageOrientation

    var size: CGSize { PageSize.a4(orientation) }
}

/// `notebook.json` inside a notebook package. Display names live here, never in file names.
struct NotebookManifest: Codable, Equatable {
    static let currentVersion = 1

    var version: Int
    var id: UUID
    var name: String
    var orientation: PageOrientation
    /// Page size in points. Ink and photos are stored in these coordinates.
    var pageWidth: Double
    var pageHeight: Double
    var pages: [UUID]
    var created: Date
    /// The cover colour; nil for a quick note. Notebooks from before covers have none.
    var cover: CoverColor?
    /// Each page's paper and orientation, by page id. A page missing here (any page from
    /// before page styles) is squared and has the notebook's page size.
    var pageStyles: [String: PageStyle]?
    /// What a new page gets: the paper and orientation last chosen in the notebook.
    var newPageStyle: PageStyle?

    /// The notebook's original page size; pages without a style of their own have it.
    var pageSize: CGSize { CGSize(width: pageWidth, height: pageHeight) }

    func style(of page: UUID) -> PageStyle {
        pageStyles?[page.uuidString] ?? PageStyle(paper: .squared, orientation: orientation)
    }

    func size(of page: UUID) -> CGSize {
        pageStyles?[page.uuidString]?.size ?? pageSize
    }

    var styleForNewPages: PageStyle {
        newPageStyle ?? PageStyle(paper: .squared, orientation: orientation)
    }

    /// Sets the pages, and keeps styles only for pages still in the notebook.
    mutating func setPages(_ order: [UUID], styles: [UUID: PageStyle] = [:]) {
        pages = order
        let retained = Set(order.map(\.uuidString))
        var kept = (pageStyles ?? [:]).filter { retained.contains($0.key) }
        for (id, style) in styles { kept[id.uuidString] = style }
        pageStyles = kept.isEmpty ? nil : kept
    }
}

/// `library.json`: folders and the order of their contents, and what is in Recently Deleted.
/// Notebook names live in each notebook's own `notebook.json`; folder names live here.
struct LibraryManifest: Codable, Equatable {
    static let currentVersion = 3

    var version: Int
    var items: [LibraryItem]
    /// Recently Deleted, oldest first. Their notebook packages stay on disk until purged.
    var deleted: [DeletedItem]

    init(version: Int = currentVersion, items: [LibraryItem], deleted: [DeletedItem] = []) {
        self.version = version
        self.items = items
        self.deleted = deleted
    }

    private enum CodingKeys: String, CodingKey { case version, items, deleted, notebooks }

    /// Reads version 3, version 2 (no Recently Deleted, no folder colours) and version 1
    /// (`{version, notebooks: [id]}`, no folders) as a library with every notebook at the top.
    /// Newer versions are refused.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        switch version {
        case 1:
            items = try container.decode([UUID].self, forKey: .notebooks).map(LibraryItem.notebook)
            deleted = []
        case 2:
            items = try container.decode([LibraryItem].self, forKey: .items)
            deleted = []
        case Self.currentVersion:
            items = try container.decode([LibraryItem].self, forKey: .items)
            deleted = try container.decode([DeletedItem].self, forKey: .deleted)
        default: throw NotebookStoreError.unsupportedVersion(file: "library.json", version: version)
        }
    }

    /// Always writes the current version.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.currentVersion, forKey: .version)
        try container.encode(items, forKey: .items)
        try container.encode(deleted, forKey: .deleted)
    }

    // MARK: Tree

    /// The contents of a folder, or of the top level for nil.
    func items(in folder: UUID?) -> [LibraryItem] {
        guard let folder else { return items }
        return self.folder(folder)?.items ?? []
    }

    func folder(_ id: UUID) -> LibraryFolder? {
        Self.find(id, in: items).flatMap { if case .folder(let folder) = $0 { folder } else { nil } }
    }

    /// The folder holding an item, nil for the top level.
    func parent(of id: UUID) -> UUID? {
        func search(_ items: [LibraryItem], parent: UUID?) -> UUID?? {
            for item in items {
                if item.id == id { return .some(parent) }
                if case .folder(let folder) = item, let found = search(folder.items, parent: folder.id) { return found }
            }
            return nil
        }
        return search(items, parent: nil) ?? nil
    }

    /// Where an item is: its folder (nil for the top level) and its position there.
    func location(of id: UUID) -> (parent: UUID?, index: Int)? {
        let parent = parent(of: id)
        guard let index = items(in: parent).firstIndex(where: { $0.id == id }) else { return nil }
        return (parent, index)
    }

    /// Every notebook in the library, in folders or not. Recently Deleted is not included.
    var notebookIDs: [UUID] { items.flatMap(\.notebookIDs) }

    /// Every notebook in Recently Deleted, including those in deleted folders.
    var deletedNotebookIDs: [UUID] { deleted.flatMap(\.item.notebookIDs) }

    func deletedItem(_ id: UUID) -> DeletedItem? { deleted.first { $0.item.id == id } }

    /// Every folder with its depth, top-down in display order.
    var allFolders: [(folder: LibraryFolder, depth: Int)] {
        func walk(_ items: [LibraryItem], depth: Int) -> [(folder: LibraryFolder, depth: Int)] {
            items.flatMap { item -> [(folder: LibraryFolder, depth: Int)] in
                guard case .folder(let folder) = item else { return [] }
                return [(folder, depth)] + walk(folder.items, depth: depth + 1)
            }
        }
        return walk(items, depth: 0)
    }

    /// Puts an item into a folder (or the top level) at a position, or at the end for nil.
    /// False if the folder doesn't exist.
    @discardableResult
    mutating func insert(_ item: LibraryItem, into folder: UUID?, at index: Int? = nil) -> Bool {
        func put(_ list: inout [LibraryItem]) {
            list.insert(item, at: min(max(index ?? list.count, 0), list.count))
        }
        guard let folder else { put(&items); return true }
        return Self.edit(folder, in: &items) { put(&$0.items) }
    }

    /// Takes an item (and everything in it) out of the library.
    @discardableResult
    mutating func remove(_ id: UUID) -> LibraryItem? { Self.remove(id, from: &items) }

    @discardableResult
    mutating func renameFolder(_ id: UUID, to name: String) -> Bool {
        Self.edit(id, in: &items) { $0.name = name }
    }

    @discardableResult
    mutating func recolorFolder(_ id: UUID, to color: FolderColor) -> Bool {
        Self.edit(id, in: &items) { $0.color = color }
    }

    /// Moves an item, with everything in it, to the end of Recently Deleted, remembering
    /// where it was.
    @discardableResult
    mutating func trash(_ id: UUID, now: Date) -> Bool {
        guard let location = location(of: id), let item = remove(id) else { return false }
        // Whole seconds, as library.json stores them.
        let date = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
        deleted.append(DeletedItem(item: item, parent: location.parent, index: location.index, deleted: date))
        return true
    }

    /// Takes an item out of Recently Deleted, without putting it anywhere.
    @discardableResult
    mutating func removeDeleted(_ id: UUID) -> DeletedItem? {
        guard let index = deleted.firstIndex(where: { $0.item.id == id }) else { return nil }
        return deleted.remove(at: index)
    }

    /// Where a deleted item goes back to: its folder and position, or the end of the top
    /// level if that folder is gone (deleted itself, for instance).
    func recoveryDestination(for entry: DeletedItem) -> (parent: UUID?, index: Int?) {
        guard let parent = entry.parent else { return (nil, entry.index) }
        return folder(parent) != nil ? (parent, entry.index) : (nil, nil)
    }

    /// Drops a notebook from the library wherever it is: in a folder, in Recently Deleted,
    /// or in a deleted folder. For notebooks whose package is gone.
    mutating func forgetNotebook(_ id: UUID) {
        if remove(id) != nil { return }
        if removeDeleted(id) != nil { return }
        for index in deleted.indices {
            guard case .folder(var folder) = deleted[index].item else { continue }
            if Self.remove(id, from: &folder.items) != nil {
                deleted[index].item = .folder(folder)
                return
            }
        }
    }

    /// Whether an item can move into a folder: not into itself or a folder inside it.
    func canMove(_ id: UUID, to destination: UUID?) -> Bool {
        guard let item = Self.find(id, in: items) else { return false }
        guard let destination else { return true }
        guard folder(destination) != nil else { return false }
        return Self.find(destination, in: [item]) == nil
    }

    /// Moves an item to a position in a folder (or the top level), or to its end for nil.
    @discardableResult
    mutating func move(_ id: UUID, to destination: UUID?, at index: Int? = nil) -> Bool {
        guard canMove(id, to: destination), let item = remove(id) else { return false }
        return insert(item, into: destination, at: index)
    }

    private static func find(_ id: UUID, in items: [LibraryItem]) -> LibraryItem? {
        for item in items {
            if item.id == id { return item }
            if case .folder(let folder) = item, let found = find(id, in: folder.items) { return found }
        }
        return nil
    }

    private static func remove(_ id: UUID, from items: inout [LibraryItem]) -> LibraryItem? {
        if let index = items.firstIndex(where: { $0.id == id }) { return items.remove(at: index) }
        for index in items.indices {
            guard case .folder(var folder) = items[index] else { continue }
            if let removed = remove(id, from: &folder.items) {
                items[index] = .folder(folder)
                return removed
            }
        }
        return nil
    }

    private static func edit(_ id: UUID, in items: inout [LibraryItem], _ change: (inout LibraryFolder) -> Void) -> Bool {
        for index in items.indices {
            guard case .folder(var folder) = items[index] else { continue }
            if folder.id == id {
                change(&folder)
                items[index] = .folder(folder)
                return true
            }
            if edit(id, in: &folder.items, change) {
                items[index] = .folder(folder)
                return true
            }
        }
        return false
    }
}

/// Names within one folder: two folders, or two notebooks, may not share a name there.
/// Names match ignoring case and surrounding spaces, as in Files.
enum LibraryNames {
    /// The name to show: an untitled quick note shows when it was created.
    static func display(_ name: String, created: Date, id: UUID) -> String {
        guard key(name).isEmpty else { return name }
        // Keep the label stable when notes move between folders or the library is reordered.
        return created.formatted(date: .abbreviated, time: .shortened) + " · " + id.uuidString.prefix(6)
    }

    static func key(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Untitled quick notes never clash: they have no name to clash with.
    static func isTaken(_ name: String, among names: [String]) -> Bool {
        let wanted = key(name)
        guard !wanted.isEmpty else { return false }
        return names.contains { key($0) == wanted }
    }

    /// `base` if it's free, otherwise `base 2`, `base 3`, …
    static func unique(_ base: String, among names: [String]) -> String {
        guard !key(base).isEmpty else { return base }   // an untitled quick note
        let taken = Set(names.map(key))
        guard taken.contains(key(base)) else { return base }
        var number = 2
        while taken.contains(key("\(base) \(number)")) { number += 1 }
        return "\(base) \(number)"
    }
}

/// The colours a folder can have. Recently Deleted has its own grey, which isn't one of these.
enum FolderColor: String, Codable, CaseIterable {
    case blue, green, yellow, orange, purple
}

struct LibraryFolder: Codable, Equatable {
    var id: UUID
    var name: String
    var created: Date
    var items: [LibraryItem]
    var color: FolderColor = .blue
}

/// An item in Recently Deleted, with where it came from.
struct DeletedItem: Codable, Equatable {
    static let keptFor: TimeInterval = 30 * 24 * 60 * 60

    var item: LibraryItem
    /// The folder it was deleted from; nil for the top level.
    var parent: UUID?
    /// Its position in that folder.
    var index: Int
    var deleted: Date

    var expires: Date { deleted.addingTimeInterval(Self.keptFor) }

    /// Whole days left before it is removed for good, at least 1 while it's still there.
    func daysLeft(now: Date = Date()) -> Int {
        max(1, Int((expires.timeIntervalSince(now) / 86_400).rounded(.up)))
    }
}

/// An entry in the library: a notebook (named in its own package) or a folder.
enum LibraryItem: Codable, Equatable, Identifiable {
    case notebook(UUID)
    case folder(LibraryFolder)

    var id: UUID {
        switch self {
        case .notebook(let id): id
        case .folder(let folder): folder.id
        }
    }

    var notebookIDs: [UUID] {
        switch self {
        case .notebook(let id): [id]
        case .folder(let folder): folder.items.flatMap(\.notebookIDs)
        }
    }

    private enum CodingKeys: String, CodingKey { case kind, id, name, created, items, color }
    private enum Kind: String, Codable { case notebook, folder }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(UUID.self, forKey: .id)
        switch try container.decode(Kind.self, forKey: .kind) {
        case .notebook: self = .notebook(id)
        case .folder:
            // No colour (version 2) or one this version doesn't know: blue.
            let color = try container.decodeIfPresent(String.self, forKey: .color).flatMap(FolderColor.init) ?? .blue
            self = .folder(LibraryFolder(id: id, name: try container.decode(String.self, forKey: .name),
                                         created: try container.decode(Date.self, forKey: .created),
                                         items: try container.decode([LibraryItem].self, forKey: .items),
                                         color: color))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        switch self {
        case .notebook: try container.encode(Kind.notebook, forKey: .kind)
        case .folder(let folder):
            try container.encode(Kind.folder, forKey: .kind)
            try container.encode(folder.name, forKey: .name)
            try container.encode(folder.created, forKey: .created)
            try container.encode(folder.items, forKey: .items)
            try container.encode(folder.color, forKey: .color)
        }
    }
}

/// What the library shows for a notebook, read from its package.
struct NotebookSummary: Equatable {
    var id: UUID
    /// Empty for an untitled quick note; `displayName` is what to show.
    var name: String
    var created: Date
    var cover: CoverColor?
    /// The first page's size and paper, for the library tile.
    var pageSize: CGSize
    var firstPaper: PaperStyle
    var pageCount: Int
    var firstPage: UUID?
    /// The newest of the notebook's files: a saved page, or a change to its page order or name.
    var modified: Date

    var displayName: String { LibraryNames.display(name, created: created, id: id) }
}

enum NotebookStoreError: LocalizedError {
    case unsupportedVersion(file: String, version: Int)

    var errorDescription: String? {
        switch self {
        case .unsupportedVersion(let file, let version): "\(file) has version \(version), which this Inkpad cannot read."
        }
    }
}

private enum JSONFile {
    static func read<T: Decodable>(_ type: T.Type, from url: URL) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: Data(contentsOf: url))
    }

    static func write<T: Encodable>(_ value: T, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(value).write(to: url, options: .atomic)
    }
}

/// One notebook package on disk:
///
///     <notebook-id>.inkpad/
///       notebook.json
///       pages/<page-id>.page    (the DrawingStore page format)
struct NotebookStore {
    static let packageExtension = "inkpad"

    let url: URL

    var manifestURL: URL { url.appendingPathComponent("notebook.json") }
    var pagesURL: URL { url.appendingPathComponent("pages", isDirectory: true) }

    func pageURL(_ id: UUID) -> URL { pagesURL.appendingPathComponent("\(id.uuidString).page") }

    func loadManifest() throws -> NotebookManifest {
        let manifest = try JSONFile.read(NotebookManifest.self, from: manifestURL)
        guard manifest.version == NotebookManifest.currentVersion else {
            throw NotebookStoreError.unsupportedVersion(file: "notebook.json", version: manifest.version)
        }
        return manifest
    }

    /// Rewrites only the JSON. Used for page order, names and other structural changes.
    func saveManifest(_ manifest: NotebookManifest) throws {
        try JSONFile.write(manifest, to: manifestURL)
    }

    /// Nil for a page that has never been saved (a new, empty page).
    func loadPage(_ id: UUID) throws -> (drawing: PKDrawing, photos: [PagePhoto])? {
        try DrawingStore(url: pageURL(id)).loadPage()
    }

    func savePage(_ id: UUID, drawing: PKDrawing, photos: [PagePhoto]) throws {
        try DrawingStore(url: pageURL(id)).savePage(drawing, photos: photos)
    }

    /// Removes a page's file and thumbnail, if it has them. Call after the page left the manifest.
    func deletePage(_ id: UUID) throws {
        try? FileManager.default.removeItem(at: thumbnailURL(id))
        try? FileManager.default.removeItem(at: legacyThumbnailURL(id))
        let url = pageURL(id)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }

    // MARK: Thumbnails

    var thumbsURL: URL { url.appendingPathComponent("thumbs", isDirectory: true) }
    /// Named `-2` since thumbnails could have been rendered with dark-mode ink (white), so
    /// none from before is trusted.
    func thumbnailURL(_ id: UUID) -> URL { thumbsURL.appendingPathComponent("\(id.uuidString)-2.png") }
    private func legacyThumbnailURL(_ id: UUID) -> URL { thumbsURL.appendingPathComponent("\(id.uuidString).png") }

    /// The cached thumbnail (PNG data), or nil if there is none or it is older than the page file.
    /// Thumbnails are only a cache: any problem reading one just means rendering it again.
    func loadThumbnail(_ id: UUID) -> Data? {
        let manager = FileManager.default
        guard let thumbDate = (try? manager.attributesOfItem(atPath: thumbnailURL(id).path))?[.modificationDate] as? Date
        else { return nil }
        if let pageDate = (try? manager.attributesOfItem(atPath: pageURL(id).path))?[.modificationDate] as? Date,
           pageDate > thumbDate { return nil }
        return try? Data(contentsOf: thumbnailURL(id))
    }

    func saveThumbnail(_ id: UUID, png: Data) throws {
        try FileManager.default.createDirectory(at: thumbsURL, withIntermediateDirectories: true)
        try png.write(to: thumbnailURL(id), options: .atomic)
        try? FileManager.default.removeItem(at: legacyThumbnailURL(id))
    }

    /// Renames the notebook. Only notebook.json changes.
    func rename(to name: String) throws {
        var manifest = try loadManifest()
        manifest.name = name
        try saveManifest(manifest)
    }

    func summary() throws -> NotebookSummary {
        let manifest = try loadManifest()
        let manager = FileManager.default
        func date(_ url: URL) -> Date? { (try? manager.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date }
        let pageDates = manifest.pages.compactMap { date(pageURL($0)) }
        let modified = (pageDates + [date(manifestURL), manifest.created].compactMap { $0 }).max() ?? manifest.created
        let first = manifest.pages.first
        return NotebookSummary(id: manifest.id, name: manifest.name, created: manifest.created, cover: manifest.cover,
                               pageSize: first.map(manifest.size(of:)) ?? manifest.pageSize,
                               firstPaper: first.map { manifest.style(of: $0).paper } ?? .squared,
                               pageCount: manifest.pages.count, firstPage: manifest.pages.first, modified: modified)
    }

    /// Builds a complete package in a temporary folder and moves it into place, so a
    /// half-written notebook never appears. `firstPage` is copied byte for byte.
    /// Without `style`, the first page is squared, as notebooks were before page styles.
    static func create(in root: URL, name: String, orientation: PageOrientation, created: Date,
                       cover: CoverColor? = nil, style: PageStyle? = nil,
                       firstPage: URL? = nil) throws -> NotebookStore {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        let orientation = style?.orientation ?? orientation
        let first = UUID()
        let manifest = NotebookManifest(version: NotebookManifest.currentVersion, id: UUID(), name: name,
                                        orientation: orientation,
                                        pageWidth: PageSize.a4(orientation).width,
                                        pageHeight: PageSize.a4(orientation).height,
                                        pages: [first], created: created, cover: cover,
                                        pageStyles: style.map { [first.uuidString: $0] },
                                        newPageStyle: style)
        let staging = NotebookStore(url: root.appendingPathComponent(".creating-\(manifest.id.uuidString)", isDirectory: true))
        try fileManager.createDirectory(at: staging.pagesURL, withIntermediateDirectories: true)
        do {
            if let firstPage { try fileManager.copyItem(at: firstPage, to: staging.pageURL(manifest.pages[0])) }
            try staging.saveManifest(manifest)
            let final = NotebookStore(url: root.appendingPathComponent("\(manifest.id.uuidString).\(packageExtension)", isDirectory: true))
            try fileManager.moveItem(at: staging.url, to: final.url)
            return final
        } catch {
            try? fileManager.removeItem(at: staging.url)
            throw error
        }
    }
}

/// The `Notebooks` folder: `library.json` plus one package per notebook.
///
/// Every change goes through a method that takes the library manifest `inout` and writes
/// it; on a throw the caller's manifest is left as it was.
struct LibraryStore {
    let root: URL
    /// The single drawing from before notebooks. Migrated once, then left in place untouched.
    let legacyDrawingURL: URL

    var manifestURL: URL { root.appendingPathComponent("library.json") }

    private static let deletingPrefix = ".deleting-"

    func notebookStore(_ id: UUID) -> NotebookStore {
        NotebookStore(url: root.appendingPathComponent("\(id.uuidString).\(NotebookStore.packageExtension)", isDirectory: true))
    }

    /// Nil when there is no `library.json` yet. Throws for an unreadable or newer one.
    func loadManifest() throws -> LibraryManifest? {
        guard FileManager.default.fileExists(atPath: manifestURL.path) else { return nil }
        return try JSONFile.read(LibraryManifest.self, from: manifestURL)
    }

    func saveManifest(_ manifest: LibraryManifest) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONFile.write(manifest, to: manifestURL)
    }

    /// Opens the library, setting it up on the first launch.
    ///
    /// The first launch migrates the old single drawing into page 1 of a notebook named after
    /// the date, or creates an empty "Untitled" notebook; `migrated` is that notebook.
    /// `library.json` is written last, so an interrupted first launch simply migrates again.
    ///
    /// Later launches finish interrupted deletes, list notebook packages that the library
    /// lost track of (a crash while creating one) at the top level, and drop entries whose
    /// package is gone, in Recently Deleted too. Older versions are rewritten as the current one.
    func open(now: Date = Date()) throws -> (manifest: LibraryManifest, migrated: UUID?) {
        guard var manifest = try loadManifest() else {
            let hasLegacy = FileManager.default.fileExists(atPath: legacyDrawingURL.path)
            let name = hasLegacy ? now.formatted(date: .abbreviated, time: .omitted) : "Untitled"
            let created = try NotebookStore.create(in: root, name: name, orientation: .portrait, created: now,
                                                   firstPage: hasLegacy ? legacyDrawingURL : nil)
            let id = try created.loadManifest().id
            let manifest = LibraryManifest(items: [.notebook(id)])
            try saveManifest(manifest)
            return (manifest, id)
        }
        let original = manifest
        let manager = FileManager.default
        let names = try manager.contentsOfDirectory(atPath: root.path)
        for name in names where name.hasPrefix(Self.deletingPrefix) {
            try? manager.removeItem(at: root.appendingPathComponent(name))
        }
        let onDisk = Set(names.compactMap { name -> UUID? in
            guard name.hasSuffix(".\(NotebookStore.packageExtension)") else { return nil }
            return UUID(uuidString: String(name.dropLast(NotebookStore.packageExtension.count + 1)))
        })
        let listed = manifest.notebookIDs + manifest.deletedNotebookIDs
        for id in listed where !onDisk.contains(id) { manifest.forgetNotebook(id) }
        for id in onDisk.subtracting(listed).sorted(by: { $0.uuidString < $1.uuidString }) {
            manifest.insert(.notebook(id), into: nil)
        }
        if manifest != original || original.version != LibraryManifest.currentVersion {
            try saveManifest(manifest)
        }
        return (manifest, nil)
    }

    /// Creates an empty notebook at the end of a folder (or the top level).
    func createNotebook(name: String, orientation: PageOrientation, cover: CoverColor? = nil, style: PageStyle? = nil,
                        in folder: UUID?, library manifest: inout LibraryManifest, now: Date = Date()) throws -> UUID {
        let created = try NotebookStore.create(in: root, name: name, orientation: orientation, created: now,
                                               cover: cover, style: style)
        let id = try created.loadManifest().id
        var changed = manifest
        // If the folder vanished meanwhile, the notebook goes to the top level.
        if !changed.insert(.notebook(id), into: folder) { changed.insert(.notebook(id), into: nil) }
        do {
            try saveManifest(changed)
        } catch {
            try? FileManager.default.removeItem(at: created.url)
            throw error
        }
        manifest = changed
        return id
    }

    func createFolder(name: String, color: FolderColor = .blue, in folder: UUID?,
                      library manifest: inout LibraryManifest, now: Date = Date()) throws -> UUID {
        // Whole seconds, as library.json stores them.
        let created = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
        let new = LibraryFolder(id: UUID(), name: name, created: created, items: [], color: color)
        var changed = manifest
        if !changed.insert(.folder(new), into: folder) { changed.insert(.folder(new), into: nil) }
        try saveManifest(changed)
        manifest = changed
        return new.id
    }

    func renameFolder(_ id: UUID, to name: String, library manifest: inout LibraryManifest) throws {
        var changed = manifest
        guard changed.renameFolder(id, to: name) else { return }
        try saveManifest(changed)
        manifest = changed
    }

    func recolorFolder(_ id: UUID, to color: FolderColor, library manifest: inout LibraryManifest) throws {
        var changed = manifest
        guard changed.recolorFolder(id, to: color) else { return }
        try saveManifest(changed)
        manifest = changed
    }

    func move(_ id: UUID, to destination: UUID?, at index: Int? = nil, library manifest: inout LibraryManifest) throws {
        var changed = manifest
        guard changed.move(id, to: destination, at: index) else { return }
        try saveManifest(changed)
        manifest = changed
    }

    /// Moves a notebook, or a folder with everything in it, to Recently Deleted. Only
    /// `library.json` changes; the packages stay where they are.
    func trash(_ id: UUID, library manifest: inout LibraryManifest, now: Date = Date()) throws {
        var changed = manifest
        guard changed.trash(id, now: now) else { return }
        try saveManifest(changed)
        manifest = changed
    }

    /// Puts an item from Recently Deleted back where it was (see
    /// `LibraryManifest.recoveryDestination`). If its name is taken there by now, it gets a
    /// number: "Maths 2". Returns the folder it went to, or nil if it wasn't in Recently Deleted.
    @discardableResult
    func recover(_ id: UUID, library manifest: inout LibraryManifest) throws -> UUID?? {
        var changed = manifest
        guard let entry = changed.removeDeleted(id) else { return nil }
        let destination = changed.recoveryDestination(for: entry)
        let siblings = changed.items(in: destination.parent)
        var item = entry.item
        var rename: (store: NotebookStore, old: String, new: String)?
        switch item {
        case .folder(var folder):
            let names = siblings.compactMap { if case .folder(let other) = $0 { other.name } else { nil } }
            folder.name = LibraryNames.unique(folder.name, among: names)
            item = .folder(folder)
        case .notebook(let notebook):
            let store = notebookStore(notebook)
            if let old = try? store.loadManifest().name {
                let names = siblings.compactMap { sibling -> String? in
                    guard case .notebook(let other) = sibling else { return nil }
                    return try? notebookStore(other).loadManifest().name
                }
                let new = LibraryNames.unique(old, among: names)
                if new != old {
                    rename = (store, old, new)
                }
            }
        }
        changed.insert(item, into: destination.parent, at: destination.index)
        try saveRecovery(changed, rename: rename)
        manifest = changed
        return .some(destination.parent)
    }

    /// Restore the deletion as it was before recovery, including its original expiry.
    func undoRecovery(_ entry: DeletedItem, at index: Int, notebookName: String?,
                      library manifest: inout LibraryManifest) throws {
        var changed = manifest
        guard changed.remove(entry.item.id) != nil else { return }
        changed.deleted.insert(entry, at: min(index, changed.deleted.count))
        var rename: (store: NotebookStore, old: String, new: String)?
        if case .notebook(let id) = entry.item, let notebookName {
            let store = notebookStore(id)
            let current = try store.loadManifest().name
            if current != notebookName { rename = (store, current, notebookName) }
        }
        try saveRecovery(changed, rename: rename)
        manifest = changed
    }

    private func saveRecovery(_ changed: LibraryManifest,
                              rename: (store: NotebookStore, old: String, new: String)?) throws {
        if let rename { try rename.store.rename(to: rename.new) }
        do {
            try saveManifest(changed)
        } catch {
            if let rename { try? rename.store.rename(to: rename.old) }
            throw error
        }
    }

    /// Removes items from Recently Deleted for good, with their notebooks. Packages are
    /// first renamed out of the way, so a crash midway never brings a purged notebook back;
    /// the next launch finishes removing them. Returns the notebooks removed.
    @discardableResult
    func purge(library manifest: inout LibraryManifest, where shouldPurge: (DeletedItem) -> Bool) throws -> [UUID] {
        var changed = manifest
        let purged = changed.deleted.filter(shouldPurge)
        guard !purged.isEmpty else { return [] }
        changed.deleted.removeAll(where: shouldPurge)
        let notebooks = purged.flatMap(\.item.notebookIDs)
        let manager = FileManager.default
        var parked: [(from: URL, to: URL)] = []
        do {
            for notebook in notebooks {
                let package = notebookStore(notebook).url
                guard manager.fileExists(atPath: package.path) else { continue }
                let aside = root.appendingPathComponent("\(Self.deletingPrefix)\(notebook.uuidString)", isDirectory: true)
                try manager.moveItem(at: package, to: aside)
                parked.append((package, aside))
            }
            try saveManifest(changed)
        } catch {
            for move in parked { try? manager.moveItem(at: move.to, to: move.from) }
            throw error
        }
        manifest = changed
        for move in parked { try? manager.removeItem(at: move.to) }
        return notebooks
    }

    /// Removes what has been in Recently Deleted for 30 days.
    @discardableResult
    func purgeExpired(library manifest: inout LibraryManifest, now: Date = Date()) throws -> [UUID] {
        try purge(library: &manifest) { $0.expires <= now }
    }
}
