// Run with: swiftc -module-cache-path /private/tmp/inkpad-swift-module-cache Inkpad/SelectionModels.swift Tests/PageGeometryHarness.swift -framework PencilKit -framework AppKit -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker Tests/HarnessInfo.plist -o /private/tmp/inkpad-page-geometry-check && /private/tmp/inkpad-page-geometry-check
import Foundation
import PencilKit

func expect(_ condition: Bool, _ message: String) {
    guard condition else {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

@main
enum PageGeometryHarness {
    static func main() {
        func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGPath {
            CGPath(rect: CGRect(x: x, y: y, width: width, height: height), transform: nil)
        }
        // Concave, irregular polygon: the notch at upper right is outside.
        let polygon = [CGPoint(x: 0, y: 0), CGPoint(x: 8, y: 0), CGPoint(x: 8, y: 3), CGPoint(x: 3, y: 3), CGPoint(x: 3, y: 9), CGPoint(x: 0, y: 9)]
        expect(PageGeometry.contains(CGPoint(x: 1, y: 7), polygon: polygon), "irregular polygon should contain point in lower arm")
        expect(PageGeometry.contains(CGPoint(x: 7, y: 1), polygon: polygon), "irregular polygon should contain point in upper arm")
        expect(!PageGeometry.contains(CGPoint(x: 7, y: 7), polygon: polygon), "concave notch should remain outside")
        expect(!PageGeometry.contains(CGPoint(x: 0, y: 0), polygon: []), "empty polygon should be degenerate")
        expect(!PageGeometry.contains(CGPoint(x: 1, y: 1), polygon: [CGPoint(x: 0, y: 0), CGPoint(x: 2, y: 2)]), "two point polygon should be degenerate")

        expect(PageGeometry.intersects(CGPoint(x: 0, y: 5), CGPoint(x: 10, y: 5), CGPoint(x: 5, y: 0), CGPoint(x: 5, y: 10), radius: 0), "crossing segments should intersect")
        expect(PageGeometry.intersects(CGPoint(x: 0, y: 1), CGPoint(x: 10, y: 1), CGPoint(x: 5, y: 3), CGPoint(x: 5, y: 10), radius: 2.1), "nearby segments should intersect within eraser radius")
        expect(!PageGeometry.intersects(CGPoint(x: 0, y: 1), CGPoint(x: 10, y: 1), CGPoint(x: 5, y: 3), CGPoint(x: 5, y: 10), radius: 1.9), "segments outside eraser radius should not intersect")
        expect(PageGeometry.intersects(CGPoint(x: 2, y: 2), CGPoint(x: 2, y: 2), CGPoint(x: 0, y: 2), CGPoint(x: 4, y: 2), radius: 0), "degenerate point segment on other segment should intersect")
        expect(!PageGeometry.intersects(CGPoint(x: 8, y: 8), CGPoint(x: 8, y: 8), CGPoint(x: 0, y: 2), CGPoint(x: 4, y: 2), radius: 1), "distant degenerate segments should not intersect")

        let tap = ClassicEraserGeometry.sweep(points: [CGPoint(x: 20, y: 30)], radius: 8)
        expect(tap.boundingBoxOfPath == CGRect(x: 12, y: 22, width: 16, height: 16), "Classic tap sweep should be a radius-sized circle")
        let drag = ClassicEraserGeometry.sweep(points: [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0)], radius: 5)
        expect(drag.boundingBoxOfPath.minY == -5 && drag.boundingBoxOfPath.maxY == 5, "Classic drag sweep should use round radius-width edges")
        expect(drag.contains(CGPoint(x: 50, y: 0)), "Classic drag sweep should cover its centerline")

        let mask = rect(0, 0, 100, 40)
        let verticalCut = ClassicEraserGeometry.sweep(points: [CGPoint(x: 50, y: -10), CGPoint(x: 50, y: 50)], radius: 5)
        guard let split = ClassicEraserGeometry.subtract(sweep: verticalCut, from: mask, strokeBounds: CGRect(x: 0, y: 0, width: 100, height: 40), inverseTransform: .identity) else {
            fatalError("overlapping drag should subtract from an existing mask")
        }
        expect(split.contains(CGPoint(x: 20, y: 20)) && split.contains(CGPoint(x: 80, y: 20)), "subtraction should preserve both sides of the mask")
        expect(!split.contains(CGPoint(x: 50, y: 20)), "subtraction should erase the swept region")
        let repeatedCut = ClassicEraserGeometry.subtract(sweep: verticalCut, from: split, strokeBounds: CGRect(x: 0, y: 0, width: 100, height: 40), inverseTransform: .identity)
        expect(repeatedCut?.contains(CGPoint(x: 20, y: 20)) == true && repeatedCut?.contains(CGPoint(x: 80, y: 20)) == true && repeatedCut?.contains(CGPoint(x: 50, y: 20)) == false, "repeated overlapping erasure should preserve the existing split mask")

        let existingMask = rect(20, 0, 60, 40)
        let outsideExistingMask = ClassicEraserGeometry.sweep(points: [CGPoint(x: 5, y: 20)], radius: 3)
        expect(ClassicEraserGeometry.subtract(sweep: outsideExistingMask, from: existingMask, strokeBounds: CGRect(x: 0, y: 0, width: 100, height: 40), inverseTransform: .identity) == nil, "sweep outside an existing mask should not change it")
        let insideExistingMask = ClassicEraserGeometry.sweep(points: [CGPoint(x: 50, y: 20)], radius: 5)
        guard let retainedMask = ClassicEraserGeometry.subtract(sweep: insideExistingMask, from: existingMask, strokeBounds: CGRect(x: 0, y: 0, width: 100, height: 40), inverseTransform: .identity) else {
            fatalError("sweep overlapping an existing mask should subtract")
        }
        expect(!retainedMask.contains(CGPoint(x: 50, y: 20)) && retainedMask.contains(CGPoint(x: 25, y: 20)), "subtracting an existing mask should preserve untouched visible ink")

        let translatedInverse = CGAffineTransform(translationX: -100, y: 0)
        let transformedSweep = ClassicEraserGeometry.sweep(points: [CGPoint(x: 150, y: 20)], radius: 5)
        guard let transformedRemainder = ClassicEraserGeometry.subtract(sweep: transformedSweep, from: rect(0, 0, 100, 40), strokeBounds: CGRect(x: 100, y: 0, width: 100, height: 40), inverseTransform: translatedInverse) else {
            fatalError("transformed stroke should be erased in its local mask coordinates")
        }
        expect(!transformedRemainder.contains(CGPoint(x: 50, y: 20)) && transformedRemainder.contains(CGPoint(x: 20, y: 20)), "transformed sweep should map into local mask coordinates")

        let coveringSweep = ClassicEraserGeometry.sweep(points: [CGPoint(x: 50, y: -10), CGPoint(x: 50, y: 50)], radius: 60)
        guard let emptyMask = ClassicEraserGeometry.subtract(sweep: coveringSweep, from: rect(0, 0, 100, 40), strokeBounds: CGRect(x: 0, y: 0, width: 100, height: 40), inverseTransform: .identity) else {
            fatalError("full covering sweep should return an empty remainder")
        }
        expect(emptyMask.isEmpty, "full removal should produce an empty mask")
        print("PASS: polygon geometry and Classic eraser tap, drag, subtraction, transform, overlap, and full removal")
    }
}
