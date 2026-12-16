import PencilKit
import UIKit

/// Our own Pencil editing (lasso, delete-line and custom classic eraser) for the current page.
///
/// The view sits above the page strip at screen size, so selection handles and lines stay the
/// same size on screen at any zoom. It takes no touches itself: the page strip forwards Pencil
/// touches here, and fingers always reach the scroll views. Positions reported through the
/// callbacks are in page coordinates, converted through `pageView`, which carries the zoom.
final class EditorInteractionView: UIView {
    enum Mode: Equatable { case none, lasso, deleteLine, classic }
    var mode: Mode = .none { didSet { if mode != oldValue { reset() } } }
    /// The current page's view; its bounds are the page in page coordinates.
    weak var pageView: UIView? { didSet { if pageView !== oldValue { reset() } } }
    var selectionBounds: CGRect? { didSet { setNeedsDisplay() } }
    /// Eraser width in page coordinates.
    var lineWidth: CGFloat = 32
    var awaitingPastePoint = false
    var onLasso: (([CGPoint]) -> Void)?
    var onErase: (([CGPoint]) -> Void)?
    var onClassicErase: (([CGPoint]) -> Void)?
    var onMove: ((CGSize) -> Void)?
    var onResize: ((CGRect) -> Void)?
    var onTap: ((CGPoint) -> Void)?
    var onPencilInteractionBegin: (() -> Void)?
    var makeSelectionPreview: (() -> UIImage?)?
    private var selectionPreview: UIImage?

    private enum Action { case path, move, resize }
    private var action: Action?
    private var points: [CGPoint] = []
    private var start: CGPoint = .zero
    private var previewTranslation: CGSize = .zero
    private var previewBounds: CGRect?
    private var cursor: CGPoint?

    /// Forwarded Pencil touches are handled while editing, or while waiting for a paste point.
    var wantsPencil: Bool { mode != .none || awaitingPastePoint }
    /// Whether anything drawn here is tied to the page and must follow it when it scrolls or zooms.
    var needsRedrawWhenPageMoves: Bool { selectionBounds != nil || action != nil }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        contentMode = .redraw
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: Coordinates

    private var pageSize: CGSize { pageView?.bounds.size ?? .zero }

    private func pagePoint(_ touch: UITouch) -> CGPoint {
        guard let pageView else { return .zero }
        return touch.location(in: pageView)
    }

    private func toView(_ point: CGPoint) -> CGPoint {
        guard let pageView else { return point }
        return pageView.convert(point, to: self)
    }

    private func toView(_ rect: CGRect) -> CGRect {
        guard let pageView else { return rect }
        return pageView.convert(rect, to: self)
    }

    /// Screen points per page point at the current zoom.
    private var zoom: CGFloat { toView(CGRect(x: 0, y: 0, width: 100, height: 0)).width / 100 }

    /// The resize handle, in this view's (screen) coordinates.
    private func handle(for box: CGRect) -> CGRect {
        let spacing: CGFloat = min(box.width, box.height) < 60 ? 26 : 0
        return CGRect(x: box.maxX + spacing - 19, y: box.maxY + spacing - 19, width: 38, height: 38)
    }

    // MARK: Forwarded Pencil touches

    func pencilBegan(_ touch: UITouch) {
        guard wantsPencil, pageView != nil else { return }
        onPencilInteractionBegin?()
        let p = pagePoint(touch)
        start = p
        cursor = p
        previewTranslation = .zero
        previewBounds = nil
        points = [p]
        if mode == .lasso, !awaitingPastePoint, let bounds = selectionBounds {
            if handle(for: toView(bounds)).contains(touch.location(in: self)) { action = .resize; selectionPreview = makeSelectionPreview?() }
            else if toView(bounds).insetBy(dx: -8, dy: -8).contains(touch.location(in: self)) { action = .move; selectionPreview = makeSelectionPreview?() }
            else { action = .path }
        } else { action = .path }
        setNeedsDisplay()
    }

    func pencilMoved(_ touch: UITouch) {
        guard let action else { return }
        let p = pagePoint(touch)
        cursor = p
        switch action {
        case .path: points.append(p)
        case .move: previewTranslation = CGSize(width: p.x - start.x, height: p.y - start.y)
        case .resize:
            if let bounds = selectionBounds {
                let width = bounds.width
                let height = bounds.height
                let projected = ((p.x - start.x) * width + (p.y - start.y) * height) / max(width * width + height * height, 1)
                let minimum = min(1, 12 / max(max(width, height), 1))
                let horizontalLimit = (pageSize.width - bounds.minX) / max(width, 1)
                let verticalLimit = (pageSize.height - bounds.minY) / max(height, 1)
                let maximum = max(1, min(horizontalLimit, verticalLimit))
                let ratio = min(maximum, max(minimum, 1 + projected))
                previewBounds = CGRect(x: bounds.minX, y: bounds.minY, width: width * ratio, height: height * ratio)
            }
        }
        setNeedsDisplay()
    }

    func pencilEnded(_ touch: UITouch) {
        guard let action else { return }
        let p = pagePoint(touch)
        if awaitingPastePoint { onTap?(p); reset(); return }
        switch action {
        case .path:
            points.append(p)
            if mode == .lasso {
                // 8 screen points of travel make it a lasso rather than a tap, at any zoom.
                if points.count > 2, points.contains(where: { hypot($0.x - start.x, $0.y - start.y) * zoom > 8 }) { onLasso?(points) }
                else { onTap?(p) }
            } else if mode == .deleteLine { onErase?(points) }
            else if mode == .classic { onClassicErase?(points) }
        case .move:
            let delta = CGSize(width: p.x - start.x, height: p.y - start.y)
            if hypot(delta.width, delta.height) * zoom >= 1 { onMove?(delta) }
        case .resize:
            if let previewBounds, let original = selectionBounds,
               abs(previewBounds.width - original.width) >= 1 || abs(previewBounds.height - original.height) >= 1 {
                onResize?(previewBounds)
            }
        }
        reset()
    }

    func pencilCancelled() { reset() }

    private func reset() { action = nil; points = []; cursor = nil; previewBounds = nil; previewTranslation = .zero; selectionPreview = nil; setNeedsDisplay() }

    // MARK: Drawing

    override func draw(_ rect: CGRect) {
        guard pageView != nil, let context = UIGraphicsGetCurrentContext() else { return }
        let zoom = zoom
        if let bounds = previewBounds ?? selectionBounds, mode == .lasso {
            let box = toView(bounds.offsetBy(dx: previewTranslation.width, dy: previewTranslation.height))
            if let selectionPreview, action == .move || action == .resize {
                selectionPreview.draw(in: box, blendMode: .normal, alpha: 0.72)
            }
            context.setFillColor(UIColor.systemBlue.withAlphaComponent(0.07).cgColor)
            context.fill(box)
            context.setStrokeColor(UIColor.systemBlue.cgColor)
            context.setLineWidth(1.5)
            context.setLineDash(phase: 0, lengths: [5, 4])
            context.stroke(box.insetBy(dx: -2, dy: -2))
            context.setLineDash(phase: 0, lengths: [])
            let handle = handle(for: box)
            let circle = CGRect(x: handle.midX - 10, y: handle.midY - 10, width: 20, height: 20)
            context.setFillColor(UIColor.white.cgColor)
            context.fillEllipse(in: circle)
            context.setStrokeColor(UIColor.systemBlue.cgColor)
            context.strokeEllipse(in: circle)
        }
        if points.count > 1, action == .path {
            context.beginPath()
            context.move(to: toView(points[0]))
            for point in points.dropFirst() { context.addLine(to: toView(point)) }
            context.setStrokeColor(UIColor.systemBlue.cgColor)
            // The eraser trail shows the real erased width, so it scales with zoom.
            context.setLineWidth(mode == .lasso ? 1.5 : lineWidth * zoom)
            context.setLineCap(.round)
            if mode == .lasso { context.setLineDash(phase: 0, lengths: [5, 4]) }
            else { context.setStrokeColor(UIColor.systemRed.withAlphaComponent(0.25).cgColor) }
            context.strokePath()
        }
        if mode == .deleteLine || mode == .classic, let cursor {
            let center = toView(cursor), diameter = lineWidth * zoom
            let circle = CGRect(x: center.x - diameter / 2, y: center.y - diameter / 2, width: diameter, height: diameter)
            context.setStrokeColor(UIColor.systemRed.withAlphaComponent(0.75).cgColor)
            context.setLineWidth(1.5)
            context.strokeEllipse(in: circle)
        }
    }
}
