// Run with: swiftc -module-cache-path /private/tmp/inkpad-swift-module-cache Inkpad/SelectionModels.swift Inkpad/DrawingStore.swift Tests/DrawingStoreHarness.swift -framework PencilKit -framework AppKit -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker Tests/HarnessInfo.plist -o /private/tmp/inkpad-drawing-store-check && /private/tmp/inkpad-drawing-store-check
import Foundation
import PencilKit

func expect(_ condition: Bool, _ message: String) {
    guard condition else {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

func stroke(from start: CGPoint, to end: CGPoint) -> PKStroke {
    let points = [start, end].enumerated().map { index, point in
        PKStrokePoint(
            location: point,
            timeOffset: TimeInterval(index) * 0.1,
            size: CGSize(width: 5, height: 5),
            opacity: 1,
            force: 1,
            azimuth: 0,
            altitude: .pi / 2
        )
    }
    let path = PKStrokePath(controlPoints: points, creationDate: Date(timeIntervalSince1970: 1_700_000_000))
    return PKStroke(ink: PKInk(.pen, color: .black), path: path)
}

@main
enum DrawingStoreHarness {
    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("inkpad-drawing-store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("nested/drawing.pkdrawing")
        let store = DrawingStore(url: file)

        expect(try store.load() == nil, "missing file should load as nil")

        let firstDrawing = PKDrawing(strokes: [stroke(from: CGPoint(x: 10, y: 20), to: CGPoint(x: 40, y: 50))])
        try store.save(firstDrawing)
        let restored = try store.load()
        expect(restored?.strokes.count == 1, "saved nonempty drawing should restore one stroke")
        expect(restored?.bounds == firstDrawing.bounds, "restored drawing bounds should match")

        let replacement = PKDrawing(strokes: [
            stroke(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 100, y: 100)),
            stroke(from: CGPoint(x: 20, y: 0), to: CGPoint(x: 20, y: 100))
        ])
        try store.save(replacement)
        expect(try store.load()?.strokes.count == 2, "second save should replace the previous drawing")

        // A pre-page archive is a raw PencilKit drawing and remains readable.
        let legacyFile = root.appendingPathComponent("legacy.pkdrawing")
        try firstDrawing.dataRepresentation().write(to: legacyFile)
        let legacy = try DrawingStore(url: legacyFile).loadPage()
        expect(legacy?.drawing.strokes.count == 1 && legacy?.photos.isEmpty == true, "legacy raw drawing should load with no photos")

        let image = NSImage(size: CGSize(width: 4, height: 3))
        image.lockFocus()
        NSColor.systemBlue.setFill()
        NSRect(x: 0, y: 0, width: 4, height: 3).fill()
        image.unlockFocus()
        let photoData = image.tiffRepresentation!
        let photoID = UUID()
        let photoFrame = CGRect(x: 12.5, y: -8.25, width: 240, height: 180)
        let photo = PagePhoto(id: photoID, image: image, frame: photoFrame, imageData: photoData)
        try store.savePage(firstDrawing, photos: [photo])
        let page = try store.loadPage()
        expect(page?.drawing.strokes.count == 1, "page archive should restore drawing")
        expect(page?.photos.count == 1, "page archive should restore photo")
        expect(page?.photos.first?.id == photoID, "page archive should preserve photo identity")
        expect(page?.photos.first?.frame == photoFrame, "page archive should preserve photo frame")
        expect(page?.photos.first?.imageData == photoData, "page archive should preserve original photo data")
        try store.savePage(replacement, photos: [])
        let replacedPage = try store.loadPage()
        expect(replacedPage?.drawing.strokes.count == 2 && replacedPage?.photos.isEmpty == true, "saving a page without photos should replace old archive")

        // Match the app's duplicate flow: serialize/restore, translate, refresh identity,
        // then move the inserted duplicate once more.
        let sourceStroke = stroke(from: CGPoint(x: 30, y: 40), to: CGPoint(x: 70, y: 80))
        let sourceDrawing = PKDrawing(strokes: [sourceStroke])
        let sourceData = sourceDrawing.dataRepresentation()
        let decoded = try PKDrawing(data: sourceData)
        let duplicateOffset = CGAffineTransform(translationX: 24, y: 24)
        let inserted = SelectionStrokeIdentity.refreshed(decoded.transformed(using: duplicateOffset).strokes,
                                                         remappingGroups: true)
        expect(sourceDrawing.bounds == PKDrawing(strokes: [sourceStroke]).bounds,
               "duplicating should leave the original stroke path unchanged")
        expect(inserted.count == 1, "duplicate flow should insert the selected stroke")
        let onceMoved = SelectionStrokeIdentity.refreshed(
            PKDrawing(strokes: inserted).transformed(using: CGAffineTransform(translationX: 12, y: 8)).strokes)
        expect(onceMoved.count == 1, "a duplicated stroke should remain movable")
        expect(inserted[0].renderBounds == decoded.strokes[0].renderBounds.offsetBy(dx: 24, dy: 24),
               "duplicate ink render bounds should translate with the duplicate")
        expect(onceMoved[0].renderBounds == decoded.strokes[0].renderBounds.offsetBy(dx: 36, dy: 32),
               "moved duplicate ink render bounds should reflect both translations")
        expect(sourceDrawing.bounds == PKDrawing(strokes: [sourceStroke]).bounds,
               "moving the duplicate should leave the original stroke unchanged")
        if #available(macOS 27.0, *) {
            let originalID = sourceDrawing.strokes[0].id
            expect(inserted[0].id != originalID, "duplicate should receive a fresh stroke ID")
            expect(onceMoved[0].id != inserted[0].id, "moving the duplicate should receive another fresh stroke ID")
            expect(onceMoved[0].id != originalID, "moved duplicate should remain distinct from the original")
            expect(inserted[0].randomSeed == decoded.strokes[0].randomSeed,
                   "duplicate should preserve its PencilKit random seed")
            expect(onceMoved[0].randomSeed == inserted[0].randomSeed,
                   "moving duplicate should preserve its PencilKit random seed")

            let sourceGroup = UUID()
            let groupedStrokes = [sourceStroke, sourceStroke].map { stroke in
                PKStroke(ink: stroke.ink, path: stroke.path, transform: stroke.transform,
                         mask: stroke.mask, randomSeed: stroke.randomSeed, id: stroke.id,
                         renderGroupID: sourceGroup, renderState: stroke.renderState)
            }
            let remapped = SelectionStrokeIdentity.refreshed(groupedStrokes, remappingGroups: true)
            expect(remapped[0].renderGroupID == remapped[1].renderGroupID,
                   "strokes from one source render group should stay grouped after duplication")
            expect(remapped[0].renderGroupID != nil,
                   "duplicated strokes should retain a render group")
            expect(remapped[0].renderGroupID != sourceGroup,
                   "duplicated strokes should receive a fresh render group ID")
        }

        let originalPhotoFrame = CGRect(x: 30, y: 40, width: 20, height: 15)
        let translatedPhoto = PagePhoto(id: UUID(), image: image,
                                        frame: originalPhotoFrame.offsetBy(dx: 24, dy: 24), imageData: photoData)
        let movedPhoto = PagePhoto(id: translatedPhoto.id, image: image,
                                   frame: translatedPhoto.frame.offsetBy(dx: 12, dy: 8), imageData: photoData)
        expect(translatedPhoto.frame == CGRect(x: 54, y: 64, width: 20, height: 15),
               "duplicate photo bounds should translate with the duplicate")
        try store.savePage(PKDrawing(strokes: [sourceDrawing.strokes[0]] + onceMoved), photos: [movedPhoto])
        let movedPage = try store.loadPage()
        expect(movedPage?.drawing.strokes.count == 2,
               "page archive should persist the original and moved duplicate")
        expect(movedPage?.drawing.strokes[0].renderBounds == sourceDrawing.strokes[0].renderBounds,
               "page archive should preserve original ink render bounds")
        expect(movedPage?.drawing.strokes[1].renderBounds == decoded.strokes[0].renderBounds.offsetBy(dx: 36, dy: 32),
               "page archive should preserve moved duplicate ink render bounds")
        expect(movedPage?.photos.first?.frame == movedPhoto.frame,
               "moved photo bounds should persist in the page archive")

        try Data([0x00, 0x01, 0x02, 0x03]).write(to: file, options: .atomic)
        do {
            _ = try store.load()
            fputs("FAIL: corrupt drawing input should throw\n", stderr)
            exit(1)
        } catch {
            print("PASS: corrupt drawing input throws (\(type(of: error)))")
        }

        print("PASS: legacy and page archives, drawing/photo restore, frame/data preservation, replacement, and corrupt input")
    }
}
