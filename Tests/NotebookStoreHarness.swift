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

func expectValue<T>(_ value: T?, _ message: String) throws -> T {
    expect(value != nil, message)
    return value!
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

            let opened = try library.open(now: now)
            let store = library.notebookStore(try expectValue(opened.migrated, "first launch reports the migrated notebook"))
            let manifest = try store.loadManifest()
            expect(manifest.pages.count == 1, "migrated notebook has one page")
            expect(manifest.orientation == .portrait && manifest.pageSize == PageSize.a4Portrait, "migrated notebook is A4 portrait")
            expect(manifest.name == now.formatted(date: .abbreviated, time: .omitted), "migrated notebook is named after the import date")
            expect(manifest.created == now, "creation date round-trips")
            expect(try Data(contentsOf: store.pageURL(manifest.pages[0])) == legacyBytes, "page 1 is a byte-for-byte copy of the old drawing")
            expect(try store.loadPage(manifest.pages[0])?.drawing.strokes.count == 2, "migrated page loads its strokes")
            expect(try Data(contentsOf: legacy) == legacyBytes, "old drawing is left untouched")
            expect(try library.loadManifest()?.items == [.notebook(manifest.id)], "library lists the migrated notebook")
            expect(store.url.lastPathComponent == "\(manifest.id.uuidString).inkpad", "package is named by ID")
            expect(!(try FileManager.default.contentsOfDirectory(atPath: library.root.path).contains { $0.hasPrefix(".creating-") }), "no staging folder is left behind")

            // A second launch opens the same notebook instead of migrating again.
            let reopened = try library.open(now: now.addingTimeInterval(60))
            expect(reopened.migrated == nil && reopened.manifest.notebookIDs == [manifest.id], "second launch finds the same notebook")
            expect(try packages(in: library.root).count == 1, "migration runs only once")
        }

        // A first launch with no old drawing creates an empty notebook.
        do {
            let support = try makeTemporaryFolder()
            let library = LibraryStore(root: support.appendingPathComponent("Notebooks"), legacyDrawingURL: support.appendingPathComponent("drawing.pkdrawing"))
            let store = library.notebookStore(try expectValue(try library.open().migrated, "fresh library creates a notebook"))
            let manifest = try store.loadManifest()
            expect(manifest.name == "Untitled", "fresh notebook is called Untitled")
            expect(manifest.pages.count == 1, "fresh notebook has one page")
            expect(try store.loadPage(manifest.pages[0]) == nil, "fresh page has no file until it is saved")
        }

        // Saving writes only the page that changed; the manifest is not rewritten.
        do {
            let support = try makeTemporaryFolder()
            let library = LibraryStore(root: support.appendingPathComponent("Notebooks"), legacyDrawingURL: support.appendingPathComponent("none"))
            let store = library.notebookStore(try library.open().manifest.notebookIDs[0])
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
            let legacyThumb = store.thumbsURL.appendingPathComponent("\(first.uuidString).png")
            expect(store.thumbnailURL(first).lastPathComponent == "\(first.uuidString)-2.png", "thumbnails use the -2 name")
            try png.write(to: legacyThumb)
            try store.saveThumbnail(first, png: png)
            expect(!FileManager.default.fileExists(atPath: legacyThumb.path), "saving a thumbnail removes the old-name one")
            try png.write(to: legacyThumb)
            try store.deletePage(first)
            expect(!FileManager.default.fileExists(atPath: legacyThumb.path), "deleting a page removes an old-name thumbnail")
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
            do { _ = try library.open() } catch { threw = true }
            expect(threw, "unreadable library.json throws")
            expect(try Data(contentsOf: library.manifestURL) == garbage, "unreadable library.json is not replaced")
            expect(try packages(in: library.root).isEmpty, "no notebook is created over an unreadable library")

            let newer = Data(#"{"version": 4, "items": []}"#.utf8)
            try newer.write(to: library.manifestURL)
            threw = false
            do { _ = try library.open() } catch { threw = true }
            expect(threw, "a newer library.json version throws")
            expect(try Data(contentsOf: library.manifestURL) == newer, "a newer library.json is not replaced")

            let store = try NotebookStore.create(in: library.root, name: "N", orientation: .landscape, created: Date())
            expect(try store.loadManifest().pageSize == PageSize.a4(.landscape), "landscape notebook stores landscape size")
            try garbage.write(to: store.manifestURL)
            threw = false
            do { _ = try store.loadManifest() } catch { threw = true }
            expect(threw, "unreadable notebook.json throws")
        }

        // An empty library stays empty: the library screen offers to create one.
        do {
            let support = try makeTemporaryFolder()
            let library = LibraryStore(root: support.appendingPathComponent("Notebooks"), legacyDrawingURL: support.appendingPathComponent("none"))
            try library.saveManifest(LibraryManifest(items: []))
            let opened = try library.open()
            expect(opened.manifest.items.isEmpty && opened.migrated == nil, "an empty library stays empty")
            expect(try packages(in: library.root).isEmpty, "no notebook is created for an empty library")
        }

        // Version 1 (no folders) is read and rewritten as the current version.
        do {
            let support = try makeTemporaryFolder()
            let library = LibraryStore(root: support.appendingPathComponent("Notebooks"), legacyDrawingURL: support.appendingPathComponent("none"))
            let a = try NotebookStore.create(in: library.root, name: "A", orientation: .portrait, created: Date())
            let b = try NotebookStore.create(in: library.root, name: "B", orientation: .portrait, created: Date())
            let ids = [try b.loadManifest().id, try a.loadManifest().id]
            try Data(#"{"version": 1, "notebooks": ["\#(ids[0].uuidString)", "\#(ids[1].uuidString)"]}"#.utf8).write(to: library.manifestURL)
            let opened = try library.open()
            expect(opened.manifest.items == ids.map(LibraryItem.notebook), "version 1 keeps its notebooks and order")
            let raw = try String(contentsOf: library.manifestURL, encoding: .utf8)
            expect(raw.contains("\"version\" : 3") && raw.contains("\"kind\" : \"notebook\""), "version 1 is rewritten as version 3")
        }

        // Folders: create, nest, rename, move, and round-trip through library.json.
        do {
            let support = try makeTemporaryFolder()
            let library = LibraryStore(root: support.appendingPathComponent("Notebooks"), legacyDrawingURL: support.appendingPathComponent("none"))
            var manifest = try library.open().manifest
            let first = manifest.notebookIDs[0]
            let school = try library.createFolder(name: "School", in: nil, library: &manifest)
            let maths = try library.createFolder(name: "Maths", in: school, library: &manifest)
            let landscape = try library.createNotebook(name: "Sketches", orientation: .landscape, in: maths, library: &manifest)
            expect(manifest.items(in: maths) == [.notebook(landscape)], "a notebook is created inside a nested folder")
            expect(try library.notebookStore(landscape).loadManifest().pageSize == PageSize.a4(.landscape), "the chosen orientation is stored")
            expect(manifest.parent(of: landscape) == maths && manifest.parent(of: maths) == school && manifest.parent(of: first) == nil, "parents are found")
            expect(manifest.allFolders.map { "\($0.depth)\($0.folder.name)" } == ["0School", "1Maths"], "folders are listed with depth")

            try library.renameFolder(maths, to: "Algebra", library: &manifest)
            try library.notebookStore(landscape).rename(to: "Graphs")
            expect(manifest.folder(maths)?.name == "Algebra", "folders are renamed in library.json")
            expect(try library.notebookStore(landscape).summary().name == "Graphs", "notebooks are renamed in notebook.json")
            expect(try packages(in: library.root).contains("\(landscape.uuidString).inkpad"), "renaming never renames the package")

            expect(!manifest.canMove(school, to: maths), "a folder can't move into a folder inside it")
            expect(!manifest.canMove(school, to: school), "a folder can't move into itself")
            let before = manifest
            try library.move(school, to: maths, library: &manifest)
            expect(manifest == before, "an impossible move changes nothing")
            try library.move(first, to: maths, library: &manifest)
            try library.move(maths, to: nil, library: &manifest)
            expect(manifest.items.map(\.id) == [school, maths], "moved items go to the end of their new folder")
            expect(manifest.items(in: maths).map(\.id) == [landscape, first], "a moved folder keeps its contents")
            expect(try library.loadManifest() == manifest, "library.json round-trips folders")
            expect(try library.open().manifest == manifest, "reopening keeps folders")

            let summary = try library.notebookStore(landscape).summary()
            expect(summary.pageCount == 1 && summary.firstPage != nil && summary.pageSize == PageSize.a4(.landscape), "summary reads the manifest")

            // Deleting a folder moves it, with its notebooks, to Recently Deleted; the packages stay.
            try library.trash(maths, library: &manifest)
            expect(manifest.items.map(\.id) == [school] && manifest.notebookIDs.isEmpty, "a deleted folder takes its contents along")
            expect(Set(manifest.deletedNotebookIDs) == [landscape, first], "its notebooks are in Recently Deleted")
            expect(try packages(in: library.root).count == 2, "deleting keeps the packages")
            expect(try library.open().manifest == manifest, "reopening keeps Recently Deleted and doesn't recover its notebooks")

            // Purging removes them for good, and nothing else.
            try library.purge(library: &manifest) { $0.item.id == maths }
            expect(manifest.deleted.isEmpty && manifest.items.map(\.id) == [school], "purging empties Recently Deleted")
            expect(try packages(in: library.root).isEmpty, "purged notebooks' packages are removed")
            expect(!(try FileManager.default.contentsOfDirectory(atPath: library.root.path).contains { $0.hasPrefix(".deleting-") }), "nothing is left aside after a purge")
            expect(try library.loadManifest() == manifest, "the purge is saved")
        }

        // Folder colours: chosen at creation, changed later, saved; version 2 folders are blue.
        do {
            let support = try makeTemporaryFolder()
            let library = LibraryStore(root: support.appendingPathComponent("Notebooks"), legacyDrawingURL: support.appendingPathComponent("none"))
            var manifest = try library.open().manifest
            let green = try library.createFolder(name: "G", color: .green, in: nil, library: &manifest)
            let plain = try library.createFolder(name: "P", in: nil, library: &manifest)
            expect(manifest.folder(green)?.color == .green && manifest.folder(plain)?.color == .blue, "folders get the chosen colour, blue by default")
            try library.recolorFolder(plain, to: .purple, library: &manifest)
            expect(try library.loadManifest()?.folder(plain)?.color == .purple, "a new colour is saved")

            let id = UUID()
            try Data(#"{"version": 2, "items": [{"kind": "folder", "id": "\#(id.uuidString)", "name": "Old", "created": "2026-01-01T00:00:00Z", "items": []}]}"#.utf8)
                .write(to: library.manifestURL)
            let old = try library.open().manifest
            expect(old.folder(id)?.color == .blue && old.deleted.isEmpty, "a version 2 folder is blue and Recently Deleted is empty")
            expect(try String(contentsOf: library.manifestURL, encoding: .utf8).contains("\"version\" : 3"), "version 2 is rewritten as version 3")

            try Data(#"{"version": 3, "deleted": [], "items": [{"kind": "folder", "id": "\#(id.uuidString)", "name": "New", "created": "2026-01-01T00:00:00Z", "items": [], "color": "teal"}]}"#.utf8)
                .write(to: library.manifestURL)
            expect(try library.loadManifest()?.folder(id)?.color == .blue, "an unknown colour reads as blue instead of failing")
        }

        // Recently Deleted: items go back where they were, unless that's no longer possible.
        do {
            let support = try makeTemporaryFolder()
            let library = LibraryStore(root: support.appendingPathComponent("Notebooks"), legacyDrawingURL: support.appendingPathComponent("none"))
            var manifest = try library.open().manifest
            let untitled = manifest.notebookIDs[0]
            let folder = try library.createFolder(name: "F", in: nil, library: &manifest)
            let a = try library.createNotebook(name: "A", orientation: .portrait, in: folder, library: &manifest)
            let b = try library.createNotebook(name: "B", orientation: .portrait, in: folder, library: &manifest)
            let c = try library.createNotebook(name: "C", orientation: .portrait, in: folder, library: &manifest)
            let now = Date(timeIntervalSince1970: 1_800_000_000)

            // Back to the same position in the same folder.
            try library.trash(b, library: &manifest, now: now)
            let entry = try expectValue(manifest.deletedItem(b), "the deleted notebook is listed")
            expect(entry.parent == folder && entry.index == 1 && entry.deleted == now, "Recently Deleted remembers folder, position and date")
            expect(manifest.items(in: folder).map(\.id) == [a, c], "the notebook leaves its folder")
            expect(try library.recover(b, library: &manifest) == .some(folder), "recovery reports the folder")
            expect(manifest.items(in: folder).map(\.id) == [a, b, c] && manifest.deleted.isEmpty, "a recovered notebook is back in its place")
            expect(try library.recover(b, library: &manifest) == nil, "recovering something not deleted does nothing")

            // A name taken meanwhile gets a number, and the package is renamed.
            try library.trash(a, library: &manifest, now: now)
            _ = try library.createNotebook(name: "a", orientation: .portrait, in: folder, library: &manifest)
            let original = try expectValue(manifest.deletedItem(a), "A is in Recently Deleted")
            try library.recover(a, library: &manifest)
            expect(try library.notebookStore(a).summary().name == "A 2", "a recovered notebook whose name is taken gets a number")
            try library.undoRecovery(original, at: 0, notebookName: "A", library: &manifest)
            expect(try library.open().manifest.deleted == [original], "undo restores the saved deletion and its expiry")
            expect(try library.notebookStore(a).summary().name == "A", "undo restores the package name")
            try library.recover(a, library: &manifest)
            expect(try library.notebookStore(a).summary().name == "A 2", "redo resolves the same name conflict")

            // If the folder is gone, the item goes to the end of the top level.
            try library.trash(c, library: &manifest, now: now)
            try library.trash(folder, library: &manifest, now: now)
            let destination = manifest.recoveryDestination(for: try expectValue(manifest.deletedItem(c), "c is deleted"))
            expect(destination.parent == nil && destination.index == nil, "a deleted folder can't take its notebook back")
            try library.recover(c, library: &manifest)
            expect(manifest.items.map(\.id) == [untitled, c], "an item whose folder was deleted is recovered at the top level")

            // A folder taken by name gets a number too, and keeps its contents.
            _ = try library.createFolder(name: "f", in: nil, library: &manifest)
            try library.recover(folder, library: &manifest)
            expect(manifest.folder(folder)?.name == "F 2" && manifest.items(in: folder).count == 3, "a recovered folder gets a free name and keeps its contents")

            // After 30 days, items are purged on their own.
            try library.trash(untitled, library: &manifest, now: now)
            try library.trash(folder, library: &manifest, now: now.addingTimeInterval(86_400))
            expect(manifest.deletedItem(untitled)?.daysLeft(now: now) == 30, "a fresh item has 30 days left")
            expect(manifest.deletedItem(untitled)?.daysLeft(now: now.addingTimeInterval(29.5 * 86_400)) == 1, "the last day shows 1 day left")
            let purged = try library.purgeExpired(library: &manifest, now: now.addingTimeInterval(DeletedItem.keptFor))
            expect(purged == [untitled] && manifest.deletedItem(folder) != nil, "only items deleted 30 days ago are purged")
            expect(!FileManager.default.fileExists(atPath: library.notebookStore(untitled).url.path), "an expired notebook's package is removed")

            // A deleted notebook whose package vanished is dropped, also inside a deleted folder.
            try FileManager.default.removeItem(at: library.notebookStore(a).url)
            let repaired = try library.open().manifest
            expect(!repaired.deletedNotebookIDs.contains(a) && repaired.deletedItem(folder) != nil, "a vanished notebook leaves its deleted folder")
        }

        // Interrupted changes: an unlisted package is recovered, a vanished one dropped,
        // and a half-finished delete completed.
        do {
            let support = try makeTemporaryFolder()
            let library = LibraryStore(root: support.appendingPathComponent("Notebooks"), legacyDrawingURL: support.appendingPathComponent("none"))
            var manifest = try library.open().manifest
            let kept = manifest.notebookIDs[0]
            let folder = try library.createFolder(name: "F", in: nil, library: &manifest)
            let vanished = try library.createNotebook(name: "V", orientation: .portrait, in: folder, library: &manifest)
            try FileManager.default.removeItem(at: library.notebookStore(vanished).url)
            let orphan = try NotebookStore.create(in: library.root, name: "O", orientation: .portrait, created: Date())
            let aside = library.root.appendingPathComponent(".deleting-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: aside, withIntermediateDirectories: true)
            let opened = try library.open()
            expect(opened.manifest.notebookIDs == [kept, try orphan.loadManifest().id], "unlisted packages are recovered at the top level, vanished ones dropped")
            expect(opened.manifest.folder(folder)?.items.isEmpty == true, "the folder of a vanished notebook stays")
            expect(!FileManager.default.fileExists(atPath: aside.path), "an interrupted delete is finished")
            expect(try library.loadManifest() == opened.manifest, "the repaired library is saved")
        }

        // Opening an existing library must surface directory enumeration failures.
        do {
            let support = try makeTemporaryFolder()
            let library = LibraryStore(root: support.appendingPathComponent("Notebooks"),
                                       legacyDrawingURL: support.appendingPathComponent("none"))
            let manifest = try library.open().manifest
            let originalBytes = try Data(contentsOf: library.manifestURL)
            try FileManager.default.setAttributes([.posixPermissions: 0o300], ofItemAtPath: library.root.path)
            defer {
                try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: library.root.path)
                try? FileManager.default.removeItem(at: support)
            }

            // Some environments (including privileged users) ignore mode bits. Skip there.
            do {
                _ = try FileManager.default.contentsOfDirectory(atPath: library.root.path)
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: library.root.path)
                print("SKIP: directory permission bits do not prevent enumeration")
            } catch {
                var threw = false
                do { _ = try library.open() } catch { threw = true }
                expect(threw, "directory enumeration failure is propagated by library.open")
                expect(try Data(contentsOf: library.manifestURL) == originalBytes,
                       "directory enumeration failure leaves library.json untouched")
                expect(manifest.notebookIDs.count == 1, "permission fixture contains an existing notebook")
            }
        }

        // Names within a folder: case and surrounding spaces don't make a name different.
        do {
            expect(LibraryNames.isTaken("math", among: ["Math"]), "names match ignoring case")
            expect(LibraryNames.isTaken("  Math ", among: ["Math"]), "names match ignoring surrounding spaces")
            expect(!LibraryNames.isTaken("Maths", among: ["Math"]), "a different name is free")
            expect(!LibraryNames.isTaken("Math", among: []), "an empty folder takes no names")
            expect(LibraryNames.unique("New Folder", among: ["Other"]) == "New Folder", "a free default is kept")
            expect(LibraryNames.unique("New Folder", among: ["new folder"]) == "New Folder 2", "a taken default gets 2")
            expect(LibraryNames.unique("New Folder", among: ["New Folder", "New Folder 2", "New Folder 3"]) == "New Folder 4",
                   "numbering skips taken numbers")
        }

        print("PASS: A4 sizes, legacy migration (once, byte-for-byte), fresh notebook, per-page saving, page order, thumbnails, unreadable and newer files, library v1 upgrade, folders, move, rename, delete, repair, unique names")
    }
}
