import PencilKit
import UIKit

/// Pencil input in page coordinates. Only Pencil touches trigger editing actions.
final class EditorInteractionView: UIView {
    enum Mode: Equatable { case none, lasso, deleteLine, classic }
    var mode: Mode = .none { didSet { if mode != oldValue { reset() } } }
    var pageOffset: CGPoint = .zero { didSet { if pageOffset != oldValue { setNeedsDisplay() } } }
    var selectionBounds: CGRect? { didSet { setNeedsDisplay() } }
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

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isMultipleTouchEnabled = true
        contentMode = .redraw
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard mode != .none else { return false }
        return true
    }

    private func pagePoint(_ touch: UITouch) -> CGPoint {
        let p = touch.location(in: self)
        return CGPoint(x: p.x + pageOffset.x, y: p.y + pageOffset.y)
    }

    private var handle: CGRect? {
        guard let bounds = selectionBounds else { return nil }
        let spacing: CGFloat = min(bounds.width, bounds.height) < 60 ? 26 : 0
        return CGRect(x: bounds.maxX - pageOffset.x + spacing - 19, y: bounds.maxY - pageOffset.y + spacing - 19, width: 38, height: 38)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first(where: { $0.type == .pencil }) else { return }
        onPencilInteractionBegin?()
        let p = pagePoint(touch)
        start = p
        cursor = p
        previewTranslation = .zero
        previewBounds = nil
        points = [p]
        if mode == .lasso, let bounds = selectionBounds {
            let local = CGPoint(x: p.x - pageOffset.x, y: p.y - pageOffset.y)
            if handle?.contains(local) == true { action = .resize; selectionPreview = makeSelectionPreview?() }
            else if bounds.insetBy(dx: -8, dy: -8).contains(p) { action = .move; selectionPreview = makeSelectionPreview?() }
            else { action = .path }
        } else { action = .path }
        setNeedsDisplay()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first(where: { $0.type == .pencil }), let action else { return }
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
                let horizontalLimit = (1600 - bounds.minX) / max(width, 1)
                let verticalLimit = (2200 - bounds.minY) / max(height, 1)
                let maximum = max(1, min(horizontalLimit, verticalLimit))
                let ratio = min(maximum, max(minimum, 1 + projected))
                previewBounds = CGRect(x: bounds.minX, y: bounds.minY, width: width * ratio, height: height * ratio)
            }
        }
        setNeedsDisplay()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first(where: { $0.type == .pencil }), let action else { return }
        let p = pagePoint(touch)
        if awaitingPastePoint { onTap?(p); reset(); return }
        switch action {
        case .path:
            points.append(p)
            if mode == .lasso {
                if points.count > 2, points.contains(where: { hypot($0.x - start.x, $0.y - start.y) > 8 }) { onLasso?(points) }
                else { onTap?(p) }
            } else if mode == .deleteLine { onErase?(points) }
            else if mode == .classic { onClassicErase?(points) }
        case .move:
            let delta = CGSize(width: p.x - start.x, height: p.y - start.y)
            if hypot(delta.width, delta.height) >= 1 { onMove?(delta) }
        case .resize:
            if let previewBounds, let original = selectionBounds,
               abs(previewBounds.width - original.width) >= 1 || abs(previewBounds.height - original.height) >= 1 {
                onResize?(previewBounds)
            }
        }
        reset()
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard touches.contains(where: { $0.type == .pencil }) else { return }
        reset()
    }
    private func reset() { action = nil; points = []; cursor = nil; previewBounds = nil; previewTranslation = .zero; selectionPreview = nil; setNeedsDisplay() }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        if let bounds = previewBounds ?? selectionBounds, mode == .lasso {
            let box = bounds.offsetBy(dx: -pageOffset.x + previewTranslation.width, dy: -pageOffset.y + previewTranslation.height)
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
            let spacing: CGFloat = min(bounds.width, bounds.height) < 60 ? 26 : 0
            let circle = CGRect(x: box.maxX + spacing - 10, y: box.maxY + spacing - 10, width: 20, height: 20)
            context.setFillColor(UIColor.white.cgColor)
            context.fillEllipse(in: circle)
            context.setStrokeColor(UIColor.systemBlue.cgColor)
            context.strokeEllipse(in: circle)
        }
        if points.count > 1, action == .path {
            context.beginPath()
            let first = points[0]
            context.move(to: CGPoint(x: first.x - pageOffset.x, y: first.y - pageOffset.y))
            for point in points.dropFirst() { context.addLine(to: CGPoint(x: point.x - pageOffset.x, y: point.y - pageOffset.y)) }
            context.setStrokeColor(UIColor.systemBlue.cgColor)
            context.setLineWidth(mode == .lasso ? 1.5 : lineWidth)
            context.setLineCap(.round)
            if mode == .lasso { context.setLineDash(phase: 0, lengths: [5, 4]) }
            else { context.setStrokeColor(UIColor.systemRed.withAlphaComponent(0.25).cgColor) }
            context.strokePath()
        }
        if mode == .deleteLine || mode == .classic, let cursor {
            let circle = CGRect(x: cursor.x - pageOffset.x - lineWidth / 2, y: cursor.y - pageOffset.y - lineWidth / 2, width: lineWidth, height: lineWidth)
            context.setStrokeColor(UIColor.systemRed.withAlphaComponent(0.75).cgColor)
            context.setLineWidth(1.5)
            context.strokeEllipse(in: circle)
        }
    }
}
