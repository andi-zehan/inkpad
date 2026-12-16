import Foundation
import PencilKit
import CoreGraphics
#if canImport(UIKit)
import UIKit
typealias PageImage = UIImage
#elseif canImport(AppKit)
import AppKit
typealias PageImage = NSImage
#endif

struct PagePhoto: Identifiable {
    var id: UUID
    var image: PageImage
    var frame: CGRect
    var imageData: Data

    init(id: UUID, image: PageImage, frame: CGRect, imageData: Data? = nil) {
        self.id = id
        self.image = image
        self.frame = frame
        #if canImport(UIKit)
        self.imageData = imageData ?? image.pngData() ?? Data()
        #else
        self.imageData = imageData ?? image.tiffRepresentation ?? Data()
        #endif
    }
}

struct PageSelection {
    var strokeIndices: [Int]
    var photoIDs: [UUID]
    var bounds: CGRect
}

enum SelectionStrokeIdentity {
    /// Rebuild only the strokes being inserted or transformed so PencilKit does not
    /// reuse their cached render identity from the source drawing.
    static func refreshed(_ strokes: [PKStroke], remappingGroups: Bool = false) -> [PKStroke] {
        var newGroupIDs: [UUID: UUID] = [:]
        return strokes.map { stroke in
            if #available(iOS 27.0, macOS 27.0, *) {
                let groupID = stroke.renderGroupID.map { original in
                    guard remappingGroups else { return original }
                    if let existing = newGroupIDs[original] { return existing }
                    let fresh = UUID()
                    newGroupIDs[original] = fresh
                    return fresh
                }
                return PKStroke(ink: stroke.ink, path: stroke.path, transform: stroke.transform,
                                mask: stroke.mask, randomSeed: stroke.randomSeed, id: UUID(),
                                renderGroupID: groupID, renderState: stroke.renderState)
            }
            return PKStroke(ink: stroke.ink, path: stroke.path, transform: stroke.transform,
                            mask: stroke.mask, randomSeed: stroke.randomSeed)
        }
    }
}

enum ClassicEraserGeometry {
    static func sweep(points: [CGPoint], radius: CGFloat) -> CGPath {
        let line = CGMutablePath()
        guard let first = points.first else { return line }
        line.move(to: first)
        if points.count == 1 || points.allSatisfy({ $0 == first }) {
            line.addEllipse(in: CGRect(x: first.x - radius, y: first.y - radius, width: radius * 2, height: radius * 2))
            return line
        } else {
            for point in points.dropFirst() { line.addLine(to: point) }
        }
        return line.copy(strokingWithWidth: radius * 2, lineCap: .round, lineJoin: .round, miterLimit: 10)
    }

    static func subtract(sweep: CGPath, from mask: CGPath?, strokeBounds: CGRect, inverseTransform: CGAffineTransform) -> CGPath? {
        var transform = inverseTransform
        guard let localSweep = sweep.copy(using: &transform) else { return nil }
        let localBounds = strokeBounds.insetBy(dx: -2, dy: -2).applying(inverseTransform).standardized
        let visible = mask ?? CGPath(rect: localBounds, transform: nil)
        guard !visible.intersection(localSweep).isEmpty else { return nil }
        return visible.subtracting(localSweep)
    }
}

enum PageGeometry {
    static func contains(_ point: CGPoint, polygon: [CGPoint]) -> Bool {
        guard polygon.count >= 3 else { return false }
        var inside = false
        var previous = polygon[polygon.count - 1]
        for current in polygon {
            if (current.y > point.y) != (previous.y > point.y) {
                let x = (previous.x - current.x) * (point.y - current.y) / (previous.y - current.y) + current.x
                if point.x < x { inside.toggle() }
            }
            previous = current
        }
        return inside
    }

    static func intersects(_ first: CGPoint, _ second: CGPoint, _ third: CGPoint, _ fourth: CGPoint, radius: CGFloat) -> Bool {
        func distance(_ point: CGPoint, to a: CGPoint, _ b: CGPoint) -> CGFloat {
            let dx = b.x - a.x, dy = b.y - a.y
            let lengthSquared = dx * dx + dy * dy
            let t = lengthSquared == 0 ? 0 : max(0, min(1, ((point.x - a.x) * dx + (point.y - a.y) * dy) / lengthSquared))
            return hypot(point.x - a.x - t * dx, point.y - a.y - t * dy)
        }
        func cross(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> CGFloat {
            (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
        }
        let c1 = cross(first, second, third), c2 = cross(first, second, fourth)
        let c3 = cross(third, fourth, first), c4 = cross(third, fourth, second)
        if c1 * c2 < 0 && c3 * c4 < 0 { return true }
        return min(distance(first, to: third, fourth), distance(second, to: third, fourth), distance(third, to: first, second), distance(fourth, to: first, second)) <= radius
    }
}
