import Combine
import PencilKit
import SwiftUI

extension InkColor {
    var uiColor: UIColor {
        return switch self {
        case .black: .black
        case .blue: UIColor(red: 0.20, green: 0.40, blue: 0.74, alpha: 1)
        case .cyan: UIColor(red: 0.08, green: 0.64, blue: 0.78, alpha: 1)
        case .green: UIColor(red: 0.16, green: 0.45, blue: 0.33, alpha: 1)
        case .lightGreen: UIColor(red: 0.42, green: 0.76, blue: 0.28, alpha: 1)
        case .red: UIColor(red: 0.73, green: 0.32, blue: 0.27, alpha: 1)
        case .yellow: UIColor(red: 0.96, green: 0.75, blue: 0.20, alpha: 1)
        case .white: .white
        }
    }

    func uiColor(for tool: WritingTool) -> UIColor {
        guard tool == .marker else { return uiColor }
        return switch self {
        case .yellow: UIColor(red: 1.0, green: 0.82, blue: 0.12, alpha: 1)
        case .red: UIColor(red: 0.96, green: 0.32, blue: 0.34, alpha: 1)
        case .blue: UIColor(red: 0.26, green: 0.60, blue: 0.96, alpha: 1)
        case .green: UIColor(red: 0.25, green: 0.78, blue: 0.47, alpha: 1)
        default: uiColor
        }
    }
}

@MainActor
final class InkpadModel: NSObject, ObservableObject, PKCanvasViewDelegate, UIPencilInteractionDelegate {
    enum OptionStrip { case tools, colors, widths, eraser, clearPage }

    @Published private(set) var settings = ToolSettings()
    @Published var openStrip: OptionStrip?
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    @Published private(set) var hasUnreadableDrawing = false
    @Published private(set) var hasInk = false
    @Published var errorMessage: String?
    @Published private(set) var photos: [PagePhoto] = []
    @Published private(set) var selection: PageSelection?

    let canvas = InkCanvasView()
    weak var gridView: GridUIView?
    private let store: DrawingStore
    private var saveTask: Task<Void, Never>?
    private var canSave = true
    private var suppressDrawingChange = false
    private let returnAfterEraseKey = "ReturnToWritingAfterErase"

    var mode: CanvasMode { settings.activeMode }
    var writingTool: WritingTool { settings.lastWritingTool }
    var writingSelection: ToolSettings.WritingSelection { settings.selection(for: writingTool) }
    var returnToWritingAfterErase: Bool { settings.returnToWritingAfterErase }
    var canClearPage: Bool { !hasUnreadableDrawing && (hasInk || !photos.isEmpty) }
    var usesCustomClassicEraser: Bool { settings.eraserKind == .classic && settings.classicWidthIndex == 2 }

    override init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        store = DrawingStore(url: support.appendingPathComponent("drawing.pkdrawing"))
        super.init()
        settings.returnToWritingAfterErase = UserDefaults.standard.object(forKey: returnAfterEraseKey) as? Bool ?? true

        let pencilInteraction = UIPencilInteraction()
        pencilInteraction.delegate = self
        canvas.addInteraction(pencilInteraction)
        let fingerBlocker = FingerTouchBlocker(target: nil, action: nil)
        fingerBlocker.drawingRecognizer = canvas.drawingGestureRecognizer
        fingerBlocker.panRecognizer = canvas.panGestureRecognizer
        canvas.addGestureRecognizer(fingerBlocker)
        let shapeHold = ShapeHoldGestureRecognizer(target: nil, action: nil)
        shapeHold.isActive = { [weak self] in self?.canSnapShape ?? false }
        shapeHold.onHold = { [weak self] in self?.snapShape($0) ?? false }
        canvas.addGestureRecognizer(shapeHold)
        canvas.drawingPolicy = .pencilOnly
        canvas.drawingGestureRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        canvas.panGestureRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        canvas.panGestureRecognizer.minimumNumberOfTouches = 1
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.alwaysBounceVertical = false
        canvas.alwaysBounceHorizontal = false
        canvas.contentSize = CGSize(width: 1600, height: 2200)
        canvas.minimumZoomScale = 1
        canvas.maximumZoomScale = 1
        setTool()
        restore()
        canvas.delegate = self
        updateUndoState()
    }

    func tapWritingTool() {
        let isCurrent = mode == .writing(writingTool)
        settings.activateWriting(writingTool)
        setTool()
        openStrip = isCurrent ? (openStrip == .tools ? nil : .tools) : nil
    }

    func selectWritingTool(_ tool: WritingTool) {
        settings.activateWriting(tool)
        setTool()
        openStrip = nil
    }

    func tapEraser() {
        let isCurrent = mode == .eraser
        settings.activateEraser()
        setTool()
        openStrip = isCurrent ? (openStrip == .eraser ? nil : .eraser) : nil
    }

    func selectLasso() {
        settings.activateLasso()
        setTool()
        openStrip = nil
    }

    func selectMove() {
        settings.activateMove()
        setTool()
        openStrip = nil
    }

    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
        togglePencilEraser()
    }

    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        togglePencilEraser()
    }

    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
        guard squeeze.phase == .ended else { return }
        togglePencilEraser()
    }

    private func togglePencilEraser() {
        settings.togglePencilEraser()
        setTool()
        openStrip = nil
    }

    func selectColor(_ color: InkColor) {
        guard settings.isColorAvailable(color) else { return }
        settings.selectColor(color, for: writingTool)
        settings.activateWriting(writingTool)
        setTool()
        openStrip = nil
    }

    func selectWidth(_ index: Int) {
        guard settings.isWidthAvailable else { return }
        if mode == .eraser {
            if settings.eraserKind == .classic { settings.selectClassicWidth(index) }
            else { settings.selectDeleteLineWidth(index) }
        } else {
            settings.selectWidth(index, for: writingTool)
        }
        setTool()
        openStrip = nil
    }

    func selectEraserKind(_ kind: EraserKind) {
        settings.eraserKind = kind
        setTool()
        openStrip = nil
    }

    func toggleStrip(_ strip: OptionStrip) {
        if strip == .clearPage && !canClearPage { return }
        if strip == .colors && !settings.isColorAvailable(writingSelection.color) { return }
        if strip == .widths && !settings.isWidthAvailable { return }
        openStrip = openStrip == strip ? nil : strip
    }

    func setReturnToWritingAfterErase(_ enabled: Bool) {
        settings.returnToWritingAfterErase = enabled
        UserDefaults.standard.set(enabled, forKey: returnAfterEraseKey)
    }

    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
        if openStrip != nil { openStrip = nil }
    }

    func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
        guard mode == .eraser else { return }
        let priorMode = mode
        settings.didEndUsingTool()
        if mode != priorMode { setTool() }
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        openStrip = nil
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        gridView?.pageOffset = scrollView.contentOffset
    }

    func undo() {
        openStrip = nil
        guard canUndo else { return }
        selection = nil
        canvas.undoManager?.undo()
        updateUndoStateSoon()
        scheduleSave()
    }

    func redo() {
        openStrip = nil
        guard canRedo else { return }
        selection = nil
        canvas.undoManager?.redo()
        updateUndoStateSoon()
        scheduleSave()
    }

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard !suppressDrawingChange else { return }
        updateUndoStateSoon()
        scheduleSave()
    }

    func saveNow() {
        saveTask?.cancel()
        saveTask = nil
        guard canSave else { return }
        do {
            try store.savePage(canvas.drawing, photos: photos)
            errorMessage = nil
        } catch {
            errorMessage = "Your drawing could not be saved. Keep Inkpad open and try again."
        }
    }

    private func restore() {
        do {
            if let page = try store.loadPage() {
                canvas.drawing = page.drawing
                photos = page.photos
            }
        } catch {
            canSave = false
            hasUnreadableDrawing = true
            canvas.isUserInteractionEnabled = false
            errorMessage = "Your saved drawing could not be opened. Inkpad will not replace it."
        }
    }

    private func setTool() {
        if mode != .lasso && selection != nil { selection = nil }
        let moving = mode == .move
        if !moving {
            canvas.setContentOffset(canvas.contentOffset, animated: false)
        }
        canvas.drawingGestureRecognizer.isEnabled = !moving && mode != .lasso && !(mode == .eraser && (settings.eraserKind == .deleteLine || usesCustomClassicEraser))
        canvas.isScrollEnabled = moving
        canvas.alwaysBounceVertical = moving
        canvas.alwaysBounceHorizontal = moving
        switch mode {
        case .writing(let tool):
            let selection = settings.selection(for: tool)
            canvas.tool = PKInkingTool(tool.inkType, color: selection.color.uiColor(for: tool), width: tool.widths[selection.widthIndex])
        case .eraser:
            canvas.tool = settings.eraserKind == .deleteLine || usesCustomClassicEraser
                ? PKEraserTool(.vector)
                : PKEraserTool(.fixedWidthBitmap, width: settings.classicWidths[settings.classicWidthIndex])
        case .move, .lasso:
            break
        }
    }

    private func scheduleSave() {
        guard canSave else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    private func updateUndoStateSoon() {
        DispatchQueue.main.async { [weak self] in self?.updateUndoState() }
    }

    private func updateUndoState() {
        let undo = canvas.undoManager?.canUndo ?? false
        let redo = canvas.undoManager?.canRedo ?? false
        let ink = !canvas.drawing.strokes.isEmpty
        if canUndo != undo { canUndo = undo }
        if canRedo != redo { canRedo = redo }
        if hasInk != ink { hasInk = ink }
    }
}

final class InkCanvasView: PKCanvasView {
    private var preparedForFirstStroke = false
    private var preparationScheduled = false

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

private final class FingerTouchBlocker: UIGestureRecognizer {
    weak var drawingRecognizer: UIGestureRecognizer?
    weak var panRecognizer: UIGestureRecognizer?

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
        if preventedGestureRecognizer === drawingRecognizer || preventedGestureRecognizer === panRecognizer {
            return false
        }
        return super.canPrevent(preventedGestureRecognizer)
    }
}

extension InkpadModel {
    private struct PageSnapshot {
        var drawing: PKDrawing
        var photos: [PagePhoto]
    }

    private func replacePage(_ next: PageSnapshot) {
        let previous = PageSnapshot(drawing: canvas.drawing, photos: photos)
        canvas.undoManager?.registerUndo(withTarget: self) { model in model.replacePage(previous) }
        suppressDrawingChange = true
        canvas.drawing = next.drawing
        photos = next.photos
        suppressDrawingChange = false
        updateUndoStateSoon()
        scheduleSave()
    }

    fileprivate var canSnapShape: Bool {
        guard case .writing(let writingTool) = mode, writingTool.shapePointSizes != nil else { return false }
        return !hasUnreadableDrawing && canvas.drawingGestureRecognizer.isEnabled
    }

    /// Replaces the stroke being drawn with a clean shape. Returns false (leaving the
    /// stroke untouched) when the drawn path is not a recognizable shape.
    fileprivate func snapShape(_ sample: ShapeHoldSample) -> Bool {
        guard canSnapShape, let tool = canvas.tool as? PKInkingTool,
              let shape = ShapeRecognizer.recognize(sample.points) else { return false }
        // Cancelling PencilKit's drawing gesture discards the in-progress raw stroke;
        // the rest of this touch is then ignored by the canvas.
        canvas.drawingGestureRecognizer.isEnabled = false
        canvas.drawingGestureRecognizer.isEnabled = true
        guard case .writing(let writingTool) = mode, let sizes = writingTool.shapePointSizes else { return false }
        let pointSize = sizes[settings.selection(for: writingTool).widthIndex]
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

    func clearPage() {
        openStrip = nil
        guard !hasUnreadableDrawing, !canvas.drawing.strokes.isEmpty || !photos.isEmpty else { return }
        selection = nil
        replacePage(PageSnapshot(drawing: PKDrawing(), photos: []))
    }

    func clearSelection() { selection = nil }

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
        let page = CGRect(origin: .zero, size: canvas.contentSize)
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

    @discardableResult
    private func putSelectionOnPasteboard() -> Bool {
        guard let chosen = selection else { return false }
        let strokes = chosen.strokeIndices.map { canvas.drawing.strokes[$0] }
        let ids = Set(chosen.photoIDs)
        let selectedPhotos = photos.filter { ids.contains($0.id) }
        let payload = SelectionPayload(drawing: PKDrawing(strokes: strokes).dataRepresentation(), photos: selectedPhotos.compactMap { photo in
            let data = photo.imageData
            return SelectionPayload.Photo(x: photo.frame.minX, y: photo.frame.minY, width: photo.frame.width, height: photo.frame.height, data: data)
        }, bounds: chosen.bounds)
        guard let data = try? PropertyListEncoder().encode(payload) else { return false }
        let preview = UIGraphicsImageRenderer(size: chosen.bounds.size).image { context in
            for photo in selectedPhotos {
                let frame = photo.frame.offsetBy(dx: -chosen.bounds.minX, dy: -chosen.bounds.minY)
                photo.image.draw(in: frame)
            }
            let ink = PKDrawing(strokes: strokes).image(from: chosen.bounds, scale: 1)
            ink.draw(at: .zero)
        }
        UIPasteboard.general.items = [["com.inkpad.editable-selection": data, "public.png": preview.pngData() ?? Data()]]
        return true
    }

    func cutSelection() { if putSelectionOnPasteboard() { deleteSelection() } }

    func duplicateSelection() {
        guard let chosen = selection else { return }
        let strokes = chosen.strokeIndices.map { canvas.drawing.strokes[$0] }
        let ids = Set(chosen.photoIDs)
        let records = photos.filter { ids.contains($0.id) }.map {
            SelectionPayload.Photo(x: $0.frame.minX, y: $0.frame.minY, width: $0.frame.width, height: $0.frame.height, data: $0.imageData)
        }
        let payload = SelectionPayload(drawing: PKDrawing(strokes: strokes).dataRepresentation(), photos: records, bounds: chosen.bounds)
        insert(payload, at: CGPoint(x: chosen.bounds.minX + 24, y: chosen.bounds.minY + 24))
    }

    func paste(at point: CGPoint) {
        guard let data = UIPasteboard.general.data(forPasteboardType: "com.inkpad.editable-selection"), let payload = try? PropertyListDecoder().decode(SelectionPayload.self, from: data) else {
            errorMessage = "The clipboard does not contain editable Inkpad content."
            return
        }
        insert(payload, at: point)
    }

    private func insert(_ payload: SelectionPayload, at point: CGPoint) {
        guard let drawing = try? PKDrawing(data: payload.drawing) else {
            errorMessage = "The clipboard content could not be opened."
            return
        }
        let x = max(0, min(point.x, canvas.contentSize.width - payload.bounds.width))
        let y = max(0, min(point.y, canvas.contentSize.height - payload.bounds.height))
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
        let visible = canvas.bounds.size
        let fit = min(1, visible.width * 0.7 / max(size.width, 1), visible.height * 0.7 / max(size.height, 1))
        let fitted = CGSize(width: size.width * fit, height: size.height * fit)
        let origin = point ?? CGPoint(x: canvas.contentOffset.x + (visible.width - fitted.width) / 2, y: canvas.contentOffset.y + (visible.height - fitted.height) / 2)
        let photo = PagePhoto(id: UUID(), image: normalized, frame: CGRect(origin: origin, size: fitted), imageData: normalized.pngData())
        replacePage(PageSnapshot(drawing: canvas.drawing, photos: photos + [photo]))
        selection = PageSelection(strokeIndices: [], photoIDs: [photo.id], bounds: photo.frame)
        selectLasso()
    }

    func eraseLines(along path: [CGPoint]) {
        guard !path.isEmpty else { return }
        let radius = settings.deleteLineWidths[settings.deleteLineWidthIndex] / 2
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
        let prior = mode
        settings.didEndUsingTool()
        if prior != mode { setTool() }
    }

    func eraseClassic(along points: [CGPoint]) {
        guard !points.isEmpty, !hasUnreadableDrawing else { return }
        let radius = settings.classicWidths[settings.classicWidthIndex] / 2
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
        let prior = mode
        settings.didEndUsingTool()
        if prior != mode { setTool() }
    }
}

private extension CGAffineTransform {
    var invertedIfPossible: CGAffineTransform? { abs(a * d - b * c) > 0.000001 ? inverted() : nil }
}

private struct SelectionPayload: Codable {
    struct Photo: Codable {
        var x, y, width, height: CGFloat
        var data: Data
    }
    var drawing: Data
    var photos: [Photo]
    var bounds: CGRect
}
