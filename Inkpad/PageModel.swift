import PencilKit
import UIKit

/// What a page needs from the notebook that owns it. Pages never read tool settings
/// directly; the notebook answers here or passes values in.
@MainActor
protocol PageModelHost: AnyObject {
    /// The page's content changed (a stroke, an undo step, or an edit of ours).
    func configureCanvas(for page: PageModel)
    func contentForPage(_ page: PageModel) -> (drawing: PKDrawing, photos: [PagePhoto])?
    func pageDidEdit(_ page: PageModel)
    func pageDidBeginUsingTool(_ page: PageModel)
    func pageDidEndUsingTool(_ page: PageModel)
    /// Point size for a snapped shape with the current tool, or nil when it can't snap.
    func shapeSnapPointSize(for page: PageModel) -> CGFloat?
}

/// How the notebook's current tool applies to one page's canvas.
struct CanvasToolConfiguration {
    /// The PencilKit tool, or nil to keep the current one (the lasso draws nothing).
    var tool: PKTool?
    /// False when our own overlay handles the Pencil (lasso, delete-line and custom
    /// classic eraser); the canvas then ignores touches entirely.
    var drawingEnabled: Bool
}

enum PageEditError: LocalizedError {
    case clipboardNotEditable
    case clipboardUnreadable

    var errorDescription: String? {
        switch self {
        case .clipboardNotEditable: "The clipboard does not contain editable Inkpad content."
        case .clipboardUnreadable: "The clipboard content could not be opened."
        }
    }
}

/// One page: its canvas, ink, photos and selection, and all editing on them. Everything
/// here works in page coordinates.
@MainActor
final class PageModel: NSObject, ObservableObject, Identifiable, PKCanvasViewDelegate {
    let id: UUID
    /// Turning a blank page gives it a new storage ID but keeps pending picker requests.
    let importID: UUID
    @Published private(set) var photos: [PagePhoto] = []
    @Published private(set) var selection: PageSelection? {
        didSet { selectionStrokeCount = selection == nil ? nil : (liveCanvas?.drawing ?? unloadedDrawing ?? PKDrawing()).strokes.count }
    }
    /// Stroke count when the selection was made; its stroke indices are valid only while it holds.
    private var selectionStrokeCount: Int?
    @Published private(set) var hasInk = false
    @Published private(set) var hasUnreadableDrawing = false
    /// The page's ruling. Changed by the notebook, which saves it and records the undo step.
    @Published var paper: PaperStyle

    private var liveCanvas: InkCanvasView?
    private var unloadedDrawing: PKDrawing?
    private var lastDrawing = PKDrawing()
    var isCanvasLoaded: Bool { liveCanvas != nil }
    var attachedCanvas: InkCanvasView? { liveCanvas }
    var unloadedContent: (drawing: PKDrawing, photos: [PagePhoto])? {
        guard let unloadedDrawing else { return nil }
        return (unloadedDrawing, photos)
    }
    var canvas: InkCanvasView {
        if let liveCanvas { return liveCanvas }
        let canvas = makeCanvas()
        if let unloadedDrawing { canvas.drawing = unloadedDrawing; self.unloadedDrawing = nil }
        else if let content = host?.contentForPage(self) {
            canvas.drawing = content.drawing
            photos = content.photos
        }
        liveCanvas = canvas
        lastDrawing = canvas.drawing
        canvas.delegate = self
        host?.configureCanvas(for: self)
        refreshInkState()
        return canvas
    }

    /// Releases the canvas; deleted pages retain content for structural undo.
    func evict(retainingContent: Bool = false) {
        guard let canvas = liveCanvas else { return }
        canvas.delegate = nil
        canvas.discardNativeUndo()
        canvas.removeFromSuperview()
        liveCanvas = nil
        unloadedDrawing = retainingContent ? canvas.drawing : nil
        if !retainingContent { photos = [] }
        lastDrawing = PKDrawing()
    }
    let size: CGSize
    weak var host: PageModelHost?
    private let undoManager: UndoManager
    /// The part of the page on screen, in page coordinates. Kept up to date by the page strip.
    var visibleRect: CGRect
    private var suppressDrawingChange = false

    var drawing: PKDrawing { canvas.drawing }
    var style: PageStyle { PageStyle(paper: paper, orientation: size.width > size.height ? .landscape : .portrait) }
    var canClear: Bool { !hasUnreadableDrawing && (hasInk || !photos.isEmpty) }

    init(id: UUID = UUID(), importID: UUID? = nil, size: CGSize, paper: PaperStyle = .squared, undoManager: UndoManager) {
        self.id = id
        self.importID = importID ?? id
        self.size = size
        self.paper = paper
        self.undoManager = undoManager
        visibleRect = CGRect(origin: .zero, size: size)
        super.init()
    }

    private func makeCanvas() -> InkCanvasView {
        let canvas = InkCanvasView()
        let fingerBlocker = FingerTouchBlocker(target: nil, action: nil)
        fingerBlocker.canvas = canvas
        canvas.addGestureRecognizer(fingerBlocker)
        let shapeHold = ShapeHoldGestureRecognizer(target: nil, action: nil)
        shapeHold.isActive = { [weak self] in self?.canSnapShape ?? false }
        shapeHold.onHold = { [weak self] in self?.snapShape($0) ?? false }
        canvas.addGestureRecognizer(shapeHold)
        canvas.drawingPolicy = .pencilOnly
        canvas.drawingGestureRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        canvas.backgroundColor = .clear
        // Pages are paper-coloured in any appearance. PencilKit adapts ink to dark mode
        // (black becomes white), so the canvas must always render as light.
        canvas.overrideUserInterfaceStyle = .light
        canvas.isOpaque = false
        // The canvas never scrolls or zooms itself: the page strip moves and scales the
        // whole page, and the canvas always covers the page at 1:1.
        canvas.isScrollEnabled = false
        canvas.showsVerticalScrollIndicator = false
        canvas.showsHorizontalScrollIndicator = false
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.frame = CGRect(origin: .zero, size: size)
        canvas.contentSize = size
        canvas.minimumZoomScale = 1
        canvas.maximumZoomScale = 1
        return canvas
    }

    /// Starts listening to the canvas. Call after loading, so loading is not an edit.
    func activate() {
        if let liveCanvas { liveCanvas.delegate = self }
        refreshInkState()
    }

    /// Sets saved content without recording an undo step.
    func load(drawing: PKDrawing, photos: [PagePhoto]) {
        if let liveCanvas { liveCanvas.drawing = drawing } else { unloadedDrawing = drawing }
        lastDrawing = drawing
        self.photos = photos
        refreshInkState()
    }

    /// The saved page exists but could not be read: lock it so nothing overwrites it.
    func markUnreadable() {
        hasUnreadableDrawing = true
        liveCanvas?.isUserInteractionEnabled = false
    }

    func apply(_ configuration: CanvasToolConfiguration) {
        guard let canvas = liveCanvas else { return }
        canvas.drawingGestureRecognizer.isEnabled = configuration.drawingEnabled
        // Off, PencilKit's own Pencil taps and long presses can't fire under our overlay.
        canvas.isUserInteractionEnabled = configuration.drawingEnabled && !hasUnreadableDrawing
        if let tool = configuration.tool { canvas.tool = tool }
    }

    func refreshInkState() {
        let ink = !(liveCanvas?.drawing ?? unloadedDrawing ?? PKDrawing()).strokes.isEmpty
        if hasInk != ink { hasInk = ink }
    }

    // MARK: Canvas delegate

    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
        host?.pageDidBeginUsingTool(self)
    }

    func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
        host?.pageDidEndUsingTool(self)
    }

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard !suppressDrawingChange else { return }
        // PencilKit changed the strokes itself (drawing, or undoing a stroke), so the
        // selection's stroke indices may no longer match.
        if let count = selectionStrokeCount, count != canvas.drawing.strokes.count { clearSelection() }
        let next = canvas.drawing
        guard next != lastDrawing else { return }
        let previous = PageSnapshot(drawing: lastDrawing, photos: photos, selection: selection)
        undoManager.registerUndo(withTarget: self) { page in page.restore(previous) }
        lastDrawing = next
        host?.pageDidEdit(self)
    }

    // MARK: Editing

    private struct PageSnapshot {
        var drawing: PKDrawing
        var photos: [PagePhoto]
        /// The selection to bring back when undo or redo returns to this snapshot.
        var selection: PageSelection?
    }

    /// Every edit of ours goes through here, so it is one undo step in the shared history.
    /// The step remembers the selection too, so undoing a lasso move keeps it selected.
    private func replacePage(_ next: PageSnapshot) {
        guard !hasUnreadableDrawing else { return }
        let canvas = canvas
        guard !hasUnreadableDrawing else { return }
        let previous = PageSnapshot(drawing: canvas.drawing, photos: photos, selection: selection)
        undoManager.registerUndo(withTarget: self) { page in page.restore(previous) }
        suppressDrawingChange = true
        canvas.drawing = next.drawing
        lastDrawing = next.drawing
        photos = next.photos
        suppressDrawingChange = false
        host?.pageDidEdit(self)
    }

    /// Undo or redo back to a snapshot, registering the opposite step.
    private func restore(_ snapshot: PageSnapshot) {
        replacePage(snapshot)
        selection = snapshot.selection
    }

    private var canSnapShape: Bool {
        !hasUnreadableDrawing && canvas.drawingGestureRecognizer.isEnabled && host?.shapeSnapPointSize(for: self) != nil
    }

    /// Replaces the stroke being drawn with a clean shape. Returns false (leaving the
    /// stroke untouched) when the drawn path is not a recognizable shape.
    private func snapShape(_ sample: ShapeHoldSample) -> Bool {
        guard canSnapShape, let pointSize = host?.shapeSnapPointSize(for: self),
              let tool = canvas.tool as? PKInkingTool,
              let shape = ShapeRecognizer.recognize(sample.points) else { return false }
        // Cancelling PencilKit's drawing gesture discards the in-progress raw stroke;
        // the rest of this touch is then ignored by the canvas.
        canvas.drawingGestureRecognizer.isEnabled = false
        canvas.drawingGestureRecognizer.isEnabled = true
        let stroke = ShapeStrokeBuilder.stroke(for: shape, ink: tool.ink, pointSize: pointSize,
                                               force: sample.force, azimuth: sample.azimuth, altitude: sample.altitude)
        // Insert after PencilKit has finished tearing down the cancelled stroke, so its
        // cleanup cannot overwrite the drawing we set.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.selection = nil
            self.replacePage(PageSnapshot(drawing: PKDrawing(strokes: self.canvas.drawing.strokes + [stroke]), photos: self.photos))
        }
        return true
    }

    func clear() {
        guard !hasUnreadableDrawing, !canvas.drawing.strokes.isEmpty || !photos.isEmpty else { return }
        replacePage(PageSnapshot(drawing: PKDrawing(), photos: []))
        selection = nil
    }

    func clearSelection() { if selection != nil { selection = nil } }

    func selectPhoto(at point: CGPoint) {
        guard let photo = photos.last(where: { $0.frame.contains(point) }) else { clearSelection(); return }
        selection = PageSelection(strokeIndices: [], photoIDs: [photo.id], bounds: photo.frame)
    }

    func select(in polygon: [CGPoint]) {
        guard polygon.count >= 3 else { clearSelection(); return }
        let polygonBounds = polygon.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
        var indices: [Int] = []
        var bounds = CGRect.null
        for (index, stroke) in canvas.drawing.strokes.enumerated() {
            guard stroke.renderBounds.intersects(polygonBounds) else { continue }
            let locations = stroke.path.map { $0.location.applying(stroke.transform) }
            if locations.contains(where: { PageGeometry.contains($0, polygon: polygon) }) {
                indices.append(index)
                bounds = bounds.union(stroke.renderBounds)
            }
        }
        let chosenPhotos = photos.filter { photo in
            let frame = photo.frame
            guard frame.intersects(polygonBounds) else { return false }
            return [CGPoint(x: frame.minX, y: frame.minY), CGPoint(x: frame.maxX, y: frame.minY), CGPoint(x: frame.minX, y: frame.maxY), CGPoint(x: frame.maxX, y: frame.maxY), CGPoint(x: frame.midX, y: frame.midY)].contains { PageGeometry.contains($0, polygon: polygon) }
        }
        for photo in chosenPhotos { bounds = bounds.union(photo.frame) }
        selection = bounds.isNull ? nil : PageSelection(strokeIndices: indices, photoIDs: chosenPhotos.map(\.id), bounds: bounds)
    }

    func moveSelection(by offset: CGSize) {
        guard let selection else { return }
        resizeSelection(to: selection.bounds.offsetBy(dx: offset.width, dy: offset.height))
    }

    func resizeSelection(to rect: CGRect) {
        guard let chosen = selection, rect.width > 0, rect.height > 0 else { return }
        let page = CGRect(origin: .zero, size: size)
        var rect = rect
        rect.size.width = min(rect.width, page.width)
        rect.size.height = min(rect.height, page.height)
        rect.origin.x = max(0, min(rect.minX, page.width - rect.width))
        rect.origin.y = max(0, min(rect.minY, page.height - rect.height))
        let from = chosen.bounds
        let scale = min(rect.width / max(from.width, 1), rect.height / max(from.height, 1))
        rect.size = CGSize(width: from.width * scale, height: from.height * scale)
        let sx = scale, sy = scale
        let transform = CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: rect.minX - from.minX * sx, ty: rect.minY - from.minY * sy)
        let original = canvas.drawing.strokes
        let moved = SelectionStrokeIdentity.refreshed(
            PKDrawing(strokes: chosen.strokeIndices.map { original[$0] }).transformed(using: transform).strokes)
        var result = original
        for (position, index) in chosen.strokeIndices.enumerated() { result[index] = moved[position] }
        let ids = Set(chosen.photoIDs)
        let updatedPhotos = photos.map { photo -> PagePhoto in
            guard ids.contains(photo.id) else { return photo }
            var copy = photo
            copy.frame = photo.frame.applying(transform)
            return copy
        }
        replacePage(PageSnapshot(drawing: PKDrawing(strokes: result), photos: updatedPhotos))
        selection = PageSelection(strokeIndices: chosen.strokeIndices, photoIDs: chosen.photoIDs, bounds: rect)
    }

    func deleteSelection() {
        guard let chosen = selection else { return }
        let indices = Set(chosen.strokeIndices), ids = Set(chosen.photoIDs)
        replacePage(PageSnapshot(drawing: PKDrawing(strokes: canvas.drawing.strokes.enumerated().filter { !indices.contains($0.offset) }.map(\.element)), photos: photos.filter { !ids.contains($0.id) }))
        selection = nil
    }

    func copySelection() { _ = putSelectionOnPasteboard() }

    func cutSelection() { if putSelectionOnPasteboard() { deleteSelection() } }

    @discardableResult
    private func putSelectionOnPasteboard() -> Bool {
        guard let chosen = selection else { return false }
        let strokes = chosen.strokeIndices.map { canvas.drawing.strokes[$0] }
        let ids = Set(chosen.photoIDs)
        let selectedPhotos = photos.filter { ids.contains($0.id) }
        let payload = SelectionPayload(drawing: PKDrawing(strokes: strokes).dataRepresentation(), photos: selectedPhotos.map { photo in
            SelectionPayload.Photo(x: photo.frame.minX, y: photo.frame.minY, width: photo.frame.width, height: photo.frame.height, data: photo.imageData)
        }, bounds: chosen.bounds)
        guard let data = try? PropertyListEncoder().encode(payload) else { return false }
        let preview = UIGraphicsImageRenderer(size: chosen.bounds.size).image { context in
            for photo in selectedPhotos {
                let frame = photo.frame.offsetBy(dx: -chosen.bounds.minX, dy: -chosen.bounds.minY)
                photo.image.draw(in: frame)
            }
            let ink = PKDrawing(strokes: strokes).lightImage(from: chosen.bounds, scale: 1)
            ink.draw(at: .zero)
        }
        UIPasteboard.general.items = [[SelectionPayload.pasteboardType: data, "public.png": preview.pngData() ?? Data()]]
        return true
    }

    func duplicateSelection() {
        guard let chosen = selection else { return }
        let strokes = chosen.strokeIndices.map { canvas.drawing.strokes[$0] }
        let ids = Set(chosen.photoIDs)
        let records = photos.filter { ids.contains($0.id) }.map {
            SelectionPayload.Photo(x: $0.frame.minX, y: $0.frame.minY, width: $0.frame.width, height: $0.frame.height, data: $0.imageData)
        }
        let payload = SelectionPayload(drawing: PKDrawing(strokes: strokes).dataRepresentation(), photos: records, bounds: chosen.bounds)
        try? insert(payload, at: CGPoint(x: chosen.bounds.minX + 24, y: chosen.bounds.minY + 24))
    }

    /// Pastes editable Inkpad content from the clipboard, which may come from another page.
    func paste(at point: CGPoint) throws {
        guard let data = UIPasteboard.general.data(forPasteboardType: SelectionPayload.pasteboardType),
              let payload = try? PropertyListDecoder().decode(SelectionPayload.self, from: data) else {
            throw PageEditError.clipboardNotEditable
        }
        try insert(payload, at: point)
    }

    private func insert(_ payload: SelectionPayload, at point: CGPoint) throws {
        guard let drawing = try? PKDrawing(data: payload.drawing) else { throw PageEditError.clipboardUnreadable }
        let x = max(0, min(point.x, size.width - payload.bounds.width))
        let y = max(0, min(point.y, size.height - payload.bounds.height))
        let transform = CGAffineTransform(translationX: x - payload.bounds.minX, y: y - payload.bounds.minY)
        let existing = canvas.drawing.strokes
        let inserted = SelectionStrokeIdentity.refreshed(drawing.transformed(using: transform).strokes,
                                                         remappingGroups: true)
        let newPhotos = payload.photos.compactMap { record -> PagePhoto? in
            guard let image = UIImage(data: record.data) else { return nil }
            return PagePhoto(id: UUID(), image: image, frame: CGRect(x: record.x + x - payload.bounds.minX, y: record.y + y - payload.bounds.minY, width: record.width, height: record.height))
        }
        replacePage(PageSnapshot(drawing: PKDrawing(strokes: existing + inserted), photos: photos + newPhotos))
        selection = PageSelection(strokeIndices: Array(existing.count..<(existing.count + inserted.count)), photoIDs: newPhotos.map(\.id), bounds: payload.bounds.offsetBy(dx: x - payload.bounds.minX, dy: y - payload.bounds.minY))
    }

    /// Adds a photo, centered in the visible part of the page unless a point is given, and selects it.
    func addPhoto(_ image: UIImage, at point: CGPoint? = nil) {
        let pixelWidth = CGFloat(image.cgImage?.width ?? Int(image.size.width * image.scale))
        let pixelHeight = CGFloat(image.cgImage?.height ?? Int(image.size.height * image.scale))
        let sourceSize = image.imageOrientation == .up ? CGSize(width: pixelWidth, height: pixelHeight) : image.size
        let normalizedScale = min(1, 2048 / max(sourceSize.width, sourceSize.height, 1))
        let normalizedSize = CGSize(width: max(1, (sourceSize.width * normalizedScale).rounded()), height: max(1, (sourceSize.height * normalizedScale).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let normalized = UIGraphicsImageRenderer(size: normalizedSize, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: normalizedSize))
        }
        let maxSide: CGFloat = 600
        let ratio = min(1, maxSide / max(normalizedSize.width, normalizedSize.height, 1))
        let size = CGSize(width: normalizedSize.width * ratio, height: normalizedSize.height * ratio)
        let visible = visibleRect.isEmpty ? CGRect(origin: .zero, size: self.size) : visibleRect
        let fit = min(1, visible.width * 0.7 / max(size.width, 1), visible.height * 0.7 / max(size.height, 1))
        let fitted = CGSize(width: size.width * fit, height: size.height * fit)
        let origin = point ?? CGPoint(x: visible.midX - fitted.width / 2, y: visible.midY - fitted.height / 2)
        let photo = PagePhoto(id: UUID(), image: normalized, frame: CGRect(origin: origin, size: fitted), imageData: normalized.pngData())
        replacePage(PageSnapshot(drawing: canvas.drawing, photos: photos + [photo]))
        selection = PageSelection(strokeIndices: [], photoIDs: [photo.id], bounds: photo.frame)
    }

    /// The "delete line" eraser: removes every stroke the path passes within `radius` of.
    func eraseLines(along path: [CGPoint], radius: CGFloat) {
        guard !path.isEmpty else { return }
        let pathSegments = path.count == 1 ? [(path[0], path[0])] : zip(path, path.dropFirst()).map { ($0, $1) }
        let pathBounds = path.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }.insetBy(dx: -radius, dy: -radius)
        let erased = canvas.drawing.strokes.filter { stroke in
            guard stroke.renderBounds.intersects(pathBounds) else { return true }
            let samples = Array(stroke.path)
            let points = samples.map { $0.location.applying(stroke.transform) }
            let strokeRadius = (samples.map { max($0.size.width, $0.size.height) }.max() ?? 0) / 2
            guard !points.isEmpty else { return true }
            let strokeSegments = points.count == 1 ? [(points[0], points[0])] : zip(points, points.dropFirst()).map { ($0, $1) }
            for (a, b) in pathSegments {
                if !stroke.renderBounds.insetBy(dx: -radius, dy: -radius).intersects(CGRect(x: min(a.x,b.x)-radius, y: min(a.y,b.y)-radius, width: abs(a.x-b.x)+2*radius, height: abs(a.y-b.y)+2*radius)) { continue }
                if strokeSegments.contains(where: { PageGeometry.intersects(a, b, $0.0, $0.1, radius: radius + strokeRadius) }) { return false }
            }
            return true
        }
        if erased.count != canvas.drawing.strokes.count {
            selection = nil
            replacePage(PageSnapshot(drawing: PKDrawing(strokes: erased), photos: photos))
        }
    }

    /// The custom classic eraser: cuts the swept area out of strokes it crosses.
    func eraseClassic(along points: [CGPoint], radius: CGFloat) {
        guard !points.isEmpty, !hasUnreadableDrawing else { return }
        let sweep = ClassicEraserGeometry.sweep(points: points, radius: radius)
        let sweepBounds = sweep.boundingBoxOfPath
        var changed = false
        let updated = canvas.drawing.strokes.compactMap { stroke -> PKStroke? in
            guard stroke.renderBounds.intersects(sweepBounds),
                  let inverse = stroke.transform.invertedIfPossible else { return stroke }
            guard let remainder = ClassicEraserGeometry.subtract(sweep: sweep, from: stroke.mask?.cgPath,
                strokeBounds: stroke.renderBounds, inverseTransform: inverse) else { return stroke }
            changed = true
            if remainder.isEmpty { return nil }
            var result = stroke
            result.mask = UIBezierPath(cgPath: remainder)
            return SelectionStrokeIdentity.refreshed([result])[0]
        }
        if changed {
            selection = nil
            replacePage(PageSnapshot(drawing: PKDrawing(strokes: updated), photos: photos))
        }
    }
}

final class InkCanvasView: PKCanvasView {
    private let nativeUndoManager: UndoManager = {
        let manager = UndoManager()
        manager.levelsOfUndo = 1
        return manager
    }()
    private var preparedForFirstStroke = false
    private var preparationScheduled = false

    /// PencilKit keeps its own internal undo registrations here. PageModel records drawing
    /// snapshots in the notebook history, allowing canvases to be released.
    override var undoManager: UndoManager? { nativeUndoManager }

    func discardNativeUndo() { nativeUndoManager.removeAllActions() }

    /// The canvas becomes first responder to warm up for the first stroke. It never takes
    /// text, so it shows no keyboard: without this, UIKit brought up the software keyboard
    /// whenever a context menu opened elsewhere (for example in the page sidebar).
    private let noKeyboard = UIView(frame: .zero)
    override var inputView: UIView? { noKeyboard }

    init() { super.init(frame: .zero) }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        restrictFingerEditGestures(in: self)
        prepareForFirstStrokeIfReady()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        restrictFingerEditGestures(in: self)
        prepareForFirstStrokeIfReady()
    }

    private func prepareForFirstStrokeIfReady() {
        guard !preparedForFirstStroke, !preparationScheduled, window != nil, bounds.width > 0, bounds.height > 0,
              isUserInteractionEnabled else { return }
        preparationScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.preparationScheduled = false
            guard self.window != nil, self.isUserInteractionEnabled else { return }
            self.preparedForFirstStroke = true
            self.layoutIfNeeded()
            _ = self.becomeFirstResponder()
            self.layer.displayIfNeeded()
            _ = self.undoManager
        }
    }

    private func restrictFingerEditGestures(in view: UIView) {
        for recognizer in view.gestureRecognizers ?? [] where recognizer is UITapGestureRecognizer || recognizer is UILongPressGestureRecognizer {
            if recognizer === drawingGestureRecognizer || recognizer === panGestureRecognizer { continue }
            let types = recognizer.allowedTouchTypes
            if types.isEmpty {
                // An empty list accepts every touch type. Limit editing gestures to Pencil.
                recognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
            } else if types.contains(NSNumber(value: UITouch.TouchType.direct.rawValue)) {
                let remaining = types.filter { $0.intValue != UITouch.TouchType.direct.rawValue }
                if remaining.isEmpty {
                    recognizer.isEnabled = false
                } else {
                    recognizer.allowedTouchTypes = remaining
                }
            }
        }
        for subview in view.subviews { restrictFingerEditGestures(in: subview) }
    }
}

/// Swallows finger touches on the canvas so PencilKit's own finger gestures (edit menus and
/// the like) never fire. Fingers still navigate: it never blocks recognizers outside the canvas.
private final class FingerTouchBlocker: UIGestureRecognizer {
    weak var canvas: PKCanvasView?

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        cancelsTouchesInView = true
        delaysTouchesBegan = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        state = .recognized
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let canvas, let view = preventedGestureRecognizer.view, view.isDescendant(of: canvas),
              preventedGestureRecognizer !== canvas.drawingGestureRecognizer else { return false }
        return super.canPrevent(preventedGestureRecognizer)
    }
}

private extension CGAffineTransform {
    var invertedIfPossible: CGAffineTransform? { abs(a * d - b * c) > 0.000001 ? inverted() : nil }
}

private struct SelectionPayload: Codable {
    static let pasteboardType = "com.inkpad.editable-selection"

    struct Photo: Codable {
        var x, y, width, height: CGFloat
        var data: Data
    }
    var drawing: Data
    var photos: [Photo]
    var bounds: CGRect
}
