import PencilKit
import UIKit

/// Small images of a notebook's pages for the sidebar, kept in memory and in the
/// notebook's `thumbs/` folder. A separate object, so only views showing thumbnails
/// redraw when one changes.
@MainActor
final class PageThumbnails: ObservableObject {
    /// Thumbnail width in pixels: the sidebar shows them about 150 pt wide.
    static let pixelWidth: CGFloat = 320

    @Published private(set) var images: [UUID: UIImage] = [:]

    func image(for id: UUID) -> UIImage? { images[id] }

    func set(_ image: UIImage, for id: UUID) { images[id] = image }

    func remove(_ id: UUID) { images[id] = nil }

    static func render(_ page: PageModel) -> UIImage {
        render(pageSize: page.size, drawing: page.drawing, photos: page.photos)
    }

    /// Paper, grid, photos, then ink, like the page on screen.
    static func render(pageSize: CGSize, drawing: PKDrawing, photos: [PagePhoto]) -> UIImage {
        let scale = pixelWidth / pageSize.width
        let size = CGSize(width: pixelWidth, height: (pageSize.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let bounds = CGRect(origin: .zero, size: pageSize)
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let cg = context.cgContext
            PageView.paper.setFill()
            cg.fill(CGRect(origin: .zero, size: size))
            cg.scaleBy(x: scale, y: scale)

            cg.setStrokeColor(PageView.gridColor.cgColor)
            cg.setLineWidth(1 / scale)
            var x = PageView.gridSpacing
            while x < bounds.width { cg.move(to: CGPoint(x: x, y: 0)); cg.addLine(to: CGPoint(x: x, y: bounds.height)); x += PageView.gridSpacing }
            var y = PageView.gridSpacing
            while y < bounds.height { cg.move(to: CGPoint(x: 0, y: y)); cg.addLine(to: CGPoint(x: bounds.width, y: y)); y += PageView.gridSpacing }
            cg.strokePath()

            for photo in photos { photo.image.draw(in: photo.frame) }
            if !drawing.strokes.isEmpty {
                drawing.lightImage(from: bounds, scale: scale).draw(in: bounds)
            }
        }
    }
}

extension PKDrawing {
    /// The ink as it looks on the page. `image(from:scale:)` follows the current appearance and
    /// turns dark ink light in dark mode; pages are always light.
    func lightImage(from rect: CGRect, scale: CGFloat) -> UIImage {
        var image = UIImage()
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            image = self.image(from: rect, scale: scale)
        }
        return image
    }
}
