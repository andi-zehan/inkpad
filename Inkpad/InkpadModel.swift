import Combine
import PencilKit
import SwiftUI

extension InkColor {
    var uiColor: UIColor {
        return switch self {
        case .black: .black
        case .blue: UIColor(red: 0.20, green: 0.40, blue: 0.74, alpha: 1)
        case .green: UIColor(red: 0.16, green: 0.45, blue: 0.33, alpha: 1)
        case .red: UIColor(red: 0.73, green: 0.32, blue: 0.27, alpha: 1)
        case .yellow: UIColor(red: 0.96, green: 0.75, blue: 0.20, alpha: 1)
        }
    }

    func uiColor(for tool: WritingTool) -> UIColor {
        guard tool == .marker else { return uiColor }
        return switch self {
        case .yellow: UIColor(red: 1.0, green: 0.82, blue: 0.12, alpha: 1)
        case .red: UIColor(red: 0.96, green: 0.32, blue: 0.34, alpha: 1)
        case .blue: UIColor(red: 0.26, green: 0.60, blue: 0.96, alpha: 1)
        case .green: UIColor(red: 0.25, green: 0.78, blue: 0.47, alpha: 1)
        case .black: uiColor
        }
    }
}

@MainActor
final class InkpadModel: NSObject, ObservableObject, PKCanvasViewDelegate {
    enum OptionStrip { case tools, colors, widths, eraser }

    @Published private(set) var settings = ToolSettings()
    @Published var openStrip: OptionStrip?
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    @Published private(set) var hasUnreadableDrawing = false
    @Published var errorMessage: String?

    let canvas = PKCanvasView()
    weak var gridView: GridUIView?
    private let store: DrawingStore
    private var saveTask: Task<Void, Never>?
    private var canSave = true
    private let returnAfterEraseKey = "ReturnToWritingAfterErase"

    var mode: CanvasMode { settings.activeMode }
    var writingTool: WritingTool { settings.lastWritingTool }
    var writingSelection: ToolSettings.WritingSelection { settings.selection(for: writingTool) }
    var returnToWritingAfterErase: Bool { settings.returnToWritingAfterErase }

    override init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        store = DrawingStore(url: support.appendingPathComponent("drawing.pkdrawing"))
        super.init()
        settings.returnToWritingAfterErase = UserDefaults.standard.object(forKey: returnAfterEraseKey) as? Bool ?? true

        canvas.delegate = self
        let fingerBlocker = FingerTouchBlocker(target: nil, action: nil)
        fingerBlocker.drawingRecognizer = canvas.drawingGestureRecognizer
        fingerBlocker.panRecognizer = canvas.panGestureRecognizer
        canvas.addGestureRecognizer(fingerBlocker)
        canvas.drawingPolicy = .pencilOnly
        canvas.panGestureRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        canvas.panGestureRecognizer.minimumNumberOfTouches = 1
        canvas.backgroundColor = UIColor(red: 0.992, green: 0.986, blue: 0.968, alpha: 1)
        canvas.isOpaque = false
        canvas.alwaysBounceVertical = false
        canvas.alwaysBounceHorizontal = false
        canvas.contentSize = CGSize(width: 1600, height: 2200)
        canvas.minimumZoomScale = 1
        canvas.maximumZoomScale = 1
        setTool()
        restore()
        updateUndoState()
    }

    func tapWritingTool() {
        let isCurrent = mode == .writing(writingTool)
        settings.activateWriting(writingTool)
        setTool()
        openStrip = isCurrent && openStrip == .tools ? nil : .tools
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
        openStrip = isCurrent && openStrip == .eraser ? nil : .eraser
    }

    func selectMove() {
        settings.activateMove()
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
            settings.selectClassicWidth(index)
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
        if strip == .colors && !settings.isColorAvailable(writingSelection.color) { return }
        if strip == .widths && !settings.isWidthAvailable { return }
        openStrip = openStrip == strip ? nil : strip
    }

    func setReturnToWritingAfterErase(_ enabled: Bool) {
        settings.returnToWritingAfterErase = enabled
        UserDefaults.standard.set(enabled, forKey: returnAfterEraseKey)
    }

    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
        openStrip = nil
    }

    func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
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
        guard canUndo else { return }
        canvas.undoManager?.undo()
        updateUndoStateSoon()
        scheduleSave()
    }

    func redo() {
        guard canRedo else { return }
        canvas.undoManager?.redo()
        updateUndoStateSoon()
        scheduleSave()
    }

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        updateUndoStateSoon()
        scheduleSave()
    }

    func saveNow() {
        saveTask?.cancel()
        saveTask = nil
        guard canSave else { return }
        do {
            try store.save(canvas.drawing)
            errorMessage = nil
        } catch {
            errorMessage = "Your drawing could not be saved. Keep Inkpad open and try again."
        }
    }

    private func restore() {
        do {
            if let drawing = try store.load() {
                canvas.drawing = drawing
            }
        } catch {
            canSave = false
            hasUnreadableDrawing = true
            canvas.isUserInteractionEnabled = false
            errorMessage = "Your saved drawing could not be opened. Inkpad will not replace it."
        }
    }

    private func setTool() {
        let moving = mode == .move
        if !moving {
            canvas.setContentOffset(canvas.contentOffset, animated: false)
        }
        canvas.drawingGestureRecognizer.isEnabled = !moving
        canvas.isScrollEnabled = moving
        canvas.alwaysBounceVertical = moving
        canvas.alwaysBounceHorizontal = moving
        switch mode {
        case .writing(let tool):
            let selection = settings.selection(for: tool)
            canvas.tool = PKInkingTool(tool.inkType, color: selection.color.uiColor(for: tool), width: tool.widths[selection.widthIndex])
        case .eraser:
            canvas.tool = settings.eraserKind == .deleteLine
                ? PKEraserTool(.vector)
                : PKEraserTool(.fixedWidthBitmap, width: settings.classicWidths[settings.classicWidthIndex])
        case .move:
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
        canUndo = canvas.undoManager?.canUndo ?? false
        canRedo = canvas.undoManager?.canRedo ?? false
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
