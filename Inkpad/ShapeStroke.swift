import CoreGraphics
import Foundation
import PencilKit

/// Builds a PencilKit stroke that traces a recognized shape.
enum ShapeStrokeBuilder {
    /// `pointSize` is a PencilKit stroke-point size (see `WritingTool.shapePointSizes`),
    /// not the visible width.
    static func stroke(for shape: RecognizedShape, ink: PKInk, pointSize: CGFloat,
                       force: CGFloat = 1, azimuth: CGFloat = 0, altitude: CGFloat = .pi / 2) -> PKStroke {
        let size = CGSize(width: pointSize, height: pointSize)
        let points = shape.tracePoints().enumerated().map { index, location in
            PKStrokePoint(location: location, timeOffset: TimeInterval(index) * 0.004, size: size, opacity: 1,
                          force: force, azimuth: azimuth, altitude: altitude)
        }
        return PKStroke(ink: ink, path: PKStrokePath(controlPoints: points, creationDate: Date()))
    }
}
