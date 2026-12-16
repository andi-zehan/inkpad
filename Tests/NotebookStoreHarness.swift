// Run with: swiftc -module-cache-path /private/tmp/inkpad-swift-module-cache Inkpad/SelectionModels.swift Inkpad/DrawingStore.swift Inkpad/NotebookStore.swift Tests/NotebookStoreHarness.swift -framework PencilKit -framework AppKit -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker Tests/HarnessInfo.plist -o /private/tmp/inkpad-notebook-store-check && /private/tmp/inkpad-notebook-store-check
import Foundation
import PencilKit

func expect(_ condition: Bool, _ message: String) {
    guard condition else {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

func stroke(_ x: CGFloat) -> PKStroke {
    let points = [CGPoint(x: x, y: 10), CGPoint(x: x + 50, y: 60)].enumerated().map { index, point in
        PKStrokePoint(location: point, timeOffset: TimeInterval(index) * 0.1, size: CGSize(width: 5, height: 5),
                      opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
    }
    return PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: Date()))
}

func makeTemporaryFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("inkpad-notebook-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func packages(in root: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasSuffix(".inkpad") }
}

@main
enum NotebookStoreHarness {
    static func main() throws {
        expect(PageSize.a4(.portrait) == CGSize(width: 1600, height: 2263), "portrait A4 keeps the original canvas width")
        expect(PageSize.a4(.landscape) == CGSize(width: 2263, height: 1600), "landscape A4 swaps the sides")
        expect(abs(PageSize.a4Portrait.height / PageSize.a4Portrait.width - 2.squareRoot()) < 0.001, "A4 ratio is 1 : √2")

        // Migration: the old drawing becomes page 1, byte for byte, and stays in place.
        do {
            let support = try makeTemporaryFolder()
            let legacy = support.appendingPathComponent("drawing.pkdrawing")
            try DrawingStore(url: legacy).save(PKDrawing(strokes: [stroke(10), stroke(100)]))
            let legacyBytes = try Data(contentsOf: legacy)
            let library = LibraryStore(root: support.appendingPathComponent("Notebooks"), legacyDrawingURL: legacy)
            let now = Date(timeIntervalSince1970: 1_800_000_000)

            let store = try library.openFirstNotebook(now: now)
            let manifest = try store.loadManifest()
            expect(manifest.pages.count == 1, "migrated notebook has one page")
            expect(manifest.orientation == .portrait && manifest.pageSize == PageSize.a4Portrait, "migrated notebook is A4 portrait")
            expect(manifest.name == now.formatted(date: .abbreviated, time: .omitted), "migrated notebook is named after the import date")
            expect(manifest.created == now, "creation date round-trips")
            expect(try Data(contentsOf: store.pageURL(manifest.pages[0])) == legacyBytes, "page 1 is a byte-for-byte copy of the old drawing")
            expect(try store.loadPage(manifest.pages[0])?.drawing.strokes.count == 2, "migrated page loads its strokes")
            expect(try Data(contentsOf: legacy) == legacyBytes, "old drawing is left untouched")
            expect(try library.loadManifest()?.notebooks == [manifest.id], "library lists the migrated notebook")
            expect(store.url.lastPathComponent == "\(manifest.id.uuidString).inkpad", "package is named by ID")
            expect(!(try FileManager.default.contentsOfDirectory(atPath: library.root.path).contains { $0.hasPrefix(".creating-") }), "no staging folder is left behind")

            // A second launch opens the same notebook instead of migrating again.
            let reopened = try library.openFirstNotebook(now: now.addingTimeInterval(60))
            expect(reopened.url == store.url, "second launch opens the same notebook")
            expect(try packages(in: library.root).count == 1, "migration runs only once")
        }

        // A first launch with no old drawing creates an empty notebook.
        do {
            let support = try makeTemporaryFolder()
            let library = LibraryStore(root: support.appendingPathComponent("Notebooks"), legacyDrawingURL: support.appendingPathComponent("drawing.pkdrawing"))
            let store = try library.openFirstNotebook()
            let manifest = try store.loadManifest()
            expect(manifest.name == "Untitled", "fresh notebook is called Untitled")
            expect(manifest.pages.count == 1, "fresh notebook has one page")
            expect(try store.loadPage(manifest.pages[0]) == nil, "fresh page has no file until it is saved")
        }

        // Saving writes only the page that changed; the manifest is not rewritten.
        do {
            let support = try makeTemporaryFolder()
            let library = LibraryStore(root: support.appendingPathComponent("Notebooks"), legacyDrawingURL: support.appendingPathComponent("none"))
            let store = try library.openFirstNotebook()
            var manifest = try store.loadManifest()
            let first = manifest.pages[0], second = UUID()
            manifest.pages.append(second)
            try store.saveManifest(manifest)
            try store.savePage(first, drawing: PKDrawing(strokes: [stroke(10)]), photos: [])
            try store.savePage(second, drawing: PKDrawing(strokes: [stroke(10), stroke(80)]), photos: [])
            let manifestBytes = try Data(contentsOf: store.manifestURL)
            let firstBytes = try Data(contentsOf: store.pageURL(first))
            try store.savePage(second, drawing: PKDrawing(strokes: [stroke(10), stroke(80), stroke(150)]), photos: [])
            expect(try Data(contentsOf: store.pageURL(first)) == firstBytes, "saving one page leaves another untouched")
            expect(try Data(contentsOf: store.manifestURL) == manifestBytes, "saving a page does not rewrite notebook.json")
            expect(try store.loadPage(second)?.drawing.strokes.count == 3, "saved page round-trips")
            expect(try store.loadManifest().pages == [first, second], "page order round-trips")

            // Thumbnails are a cache: stale once the page is saved again, gone with the page.
            let png = Data([1, 2, 3])
            expect(store.loadThumbnail(first) == nil, "no thumbnail before one is saved")
            try store.saveThumbnail(first, png: png)
            expect(store.loadThumbnail(first) == png, "a thumbnail newer than its page is used")
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-60)],
                                                  ofItemAtPath: store.thumbnailURL(first).path)
            expect(store.loadThumbnail(first) == nil, "a thumbnail older than its page is ignored")
            let unsaved = UUID()
            try store.saveThumbnail(unsaved, png: png)
            expect(store.loadThumbnail(unsaved) == png, "a never-saved page's thumbnail is used")
            try store.deletePage(first)
            expect(!FileManager.default.fileExists(atPath: store.pageURL(first).path), "deleting a page removes its file")
            expect(!FileManager.default.fileExists(atPath: store.thumbnailURL(first).path), "deleting a page removes its thumbnail")
            try store.deletePage(UUID())
        }

        // Unreadable or newer files are reported, never replaced.
        do {
            let support = try makeTemporaryFolder()
            let library = LibraryStore(root: support.appendingPathComponent("Notebooks"), legacyDrawingURL: support.appendingPathComponent("none"))
            try FileManager.default.createDirectory(at: library.root, withIntermediateDirectories: true)
            let garbage = Data("not json".utf8)
            try garbage.write(to: library.manifestURL)
            var threw = false
            do { _ = try library.openFirstNotebook() } catch { threw = true }
            expect(threw, "unreadable library.json throws")
            expect(try Data(contentsOf: library.manifestURL) == garbage, "unreadable library.json is not replaced")
            expect(try packages(in: library.root).isEmpty, "no notebook is created over an unreadable library")

            try library.saveManifest(LibraryManifest(version: 2, notebooks: []))
            threw = false
            do { _ = try library.openFirstNotebook() } catch { threw = true }
            expect(threw, "a newer library.json version throws")

            let store = try NotebookStore.create(in: library.root, name: "N", orientation: .landscape, created: Date())
            expect(try store.loadManifest().pageSize == PageSize.a4(.landscape), "landscape notebook stores landscape size")
            try garbage.write(to: store.manifestURL)
            threw = false
            do { _ = try store.loadManifest() } catch { threw = true }
            expect(threw, "unreadable notebook.json throws")
        }

        // An empty library gets a new notebook rather than failing.
        do {
            let support = try makeTemporaryFolder()
            let library = LibraryStore(root: support.appendingPathComponent("Notebooks"), legacyDrawingURL: support.appendingPathComponent("none"))
            try library.saveManifest(LibraryManifest(version: 1, notebooks: []))
            let store = try library.openFirstNotebook()
            expect(try library.loadManifest()?.notebooks == [try store.loadManifest().id], "empty library gains a notebook")
        }

        print("PASS: A4 sizes, legacy migration (once, byte-for-byte), fresh notebook, per-page saving, page order, thumbnails, unreadable and newer files")
    }
}
