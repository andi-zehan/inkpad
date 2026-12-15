// Run with: swiftc -module-cache-path /private/tmp/inkpad-swift-module-cache Inkpad/DrawingStore.swift Tests/DrawingStoreHarness.swift -framework PencilKit -o /private/tmp/inkpad-drawing-store-check && /private/tmp/inkpad-drawing-store-check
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

        try Data([0x00, 0x01, 0x02, 0x03]).write(to: file, options: .atomic)
        do {
            _ = try store.load()
            fputs("FAIL: corrupt drawing input should throw\n", stderr)
            exit(1)
        } catch {
            print("PASS: corrupt drawing input throws (\(type(of: error)))")
        }

        print("PASS: missing, real stroke save/restore, replacement, and corrupt input")
    }
}
