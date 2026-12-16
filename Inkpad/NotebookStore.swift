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

    var pageSize: CGSize { CGSize(width: pageWidth, height: pageHeight) }
}

/// `library.json`: the notebooks and their order. Folders come with the library screen.
struct LibraryManifest: Codable, Equatable {
    static let currentVersion = 1

    var version: Int
    var notebooks: [UUID]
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
        let url = pageURL(id)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }

    // MARK: Thumbnails

    var thumbsURL: URL { url.appendingPathComponent("thumbs", isDirectory: true) }
    func thumbnailURL(_ id: UUID) -> URL { thumbsURL.appendingPathComponent("\(id.uuidString).png") }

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
    }

    /// Builds a complete package in a temporary folder and moves it into place, so a
    /// half-written notebook never appears. `firstPage` is copied byte for byte.
    static func create(in root: URL, name: String, orientation: PageOrientation, created: Date,
                       firstPage: URL? = nil) throws -> NotebookStore {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        let manifest = NotebookManifest(version: NotebookManifest.currentVersion, id: UUID(), name: name,
                                        orientation: orientation,
                                        pageWidth: PageSize.a4(orientation).width,
                                        pageHeight: PageSize.a4(orientation).height,
                                        pages: [UUID()], created: created)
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
struct LibraryStore {
    let root: URL
    /// The single drawing from before notebooks. Migrated once, then left in place untouched.
    let legacyDrawingURL: URL

    var manifestURL: URL { root.appendingPathComponent("library.json") }

    func notebookStore(_ id: UUID) -> NotebookStore {
        NotebookStore(url: root.appendingPathComponent("\(id.uuidString).\(NotebookStore.packageExtension)", isDirectory: true))
    }

    func loadManifest() throws -> LibraryManifest? {
        guard FileManager.default.fileExists(atPath: manifestURL.path) else { return nil }
        let manifest = try JSONFile.read(LibraryManifest.self, from: manifestURL)
        guard manifest.version == LibraryManifest.currentVersion else {
            throw NotebookStoreError.unsupportedVersion(file: "library.json", version: manifest.version)
        }
        return manifest
    }

    func saveManifest(_ manifest: LibraryManifest) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONFile.write(manifest, to: manifestURL)
    }

    /// The notebook to show at launch: the first one in the library. On the first launch
    /// with notebooks, the old single drawing becomes page 1 of a notebook named after the
    /// date; with no old drawing, an empty notebook is created. `library.json` is written
    /// last, so an interrupted first launch simply migrates again.
    func openFirstNotebook(now: Date = Date()) throws -> NotebookStore {
        if var library = try loadManifest() {
            if let first = library.notebooks.first { return notebookStore(first) }
            let created = try NotebookStore.create(in: root, name: "Untitled", orientation: .portrait, created: now)
            library.notebooks.append(try created.loadManifest().id)
            try saveManifest(library)
            return created
        }
        let hasLegacy = FileManager.default.fileExists(atPath: legacyDrawingURL.path)
        let name = hasLegacy ? now.formatted(date: .abbreviated, time: .omitted) : "Untitled"
        let created = try NotebookStore.create(in: root, name: name, orientation: .portrait, created: now,
                                               firstPage: hasLegacy ? legacyDrawingURL : nil)
        try saveManifest(LibraryManifest(version: LibraryManifest.currentVersion, notebooks: [try created.loadManifest().id]))
        return created
    }
}
