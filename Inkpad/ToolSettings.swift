import Foundation
import PencilKit

enum WritingTool: String, CaseIterable, Identifiable {
    case ballpen, fountainPen, marker

    var id: String { rawValue }

    /// The tools behind the toolbar's pen button; the marker has its own button.
    static let pens: [WritingTool] = [.ballpen, .fountainPen]

    var name: String {
        switch self {
        case .ballpen: "Ballpen"
        case .fountainPen: "Fountain pen"
        case .marker: "Marker"
        }
    }

    var inkType: PKInk.InkType {
        switch self {
        case .ballpen: .monoline
        case .fountainPen: .fountainPen
        case .marker: .marker
        }
    }

    var colors: [InkColor] {
        self == .marker ? [.yellow, .red, .blue, .green] : [.black, .blue, .cyan, .green, .lightGreen, .red, .yellow, .white]
    }

    var widths: [CGFloat] {
        switch self {
        case .ballpen: [2, 3, 4] // 4 is PencilKit's monoline maximum
        case .fountainPen: [4, 7, 10]
        case .marker: [40, 50, 60]
        }
    }

    /// PencilKit stroke-point sizes for snapped shapes, matching `widths` by index.
    /// A point's size is not the rendered width; these are the median point sizes
    /// PencilKit stored for hand-drawn strokes on iPad. Nil for tools that don't snap shapes.
    var shapePointSizes: [CGFloat]? {
        switch self {
        // 4.0 measured for width 2; 5.0 and 6.0 estimated from 5.5 measured at the former width 3.5.
        case .ballpen: [4.0, 5.0, 6.0]
        // Snapping is off for these. Measured sizes, should it be turned back on:
        // fountain pen [3.54, 4.44, 6.16] for widths 2.5/4/7 (10 not measured); marker 22.28 for width 32
        // (8.23 and 13.78 for the former 12 and 20; 44 and 60 not measured).
        case .fountainPen, .marker: nil
        }
    }
}

enum InkColor: String, CaseIterable, Identifiable {
    case black, blue, cyan, green, lightGreen, red, yellow, white

    var id: String { rawValue }

    var name: String { self == .lightGreen ? "Light green" : rawValue.capitalized }
}

enum EraserKind: String, CaseIterable, Identifiable {
    case deleteLine, classic

    var id: String { rawValue }
    var name: String { self == .deleteLine ? "Delete Line" : "Classic" }
}

enum CanvasMode: Equatable {
    case writing(WritingTool), eraser, lasso
}

struct ToolSettings {
    struct WritingSelection {
        var color: InkColor
        var widthIndex: Int
    }

    private var ballpen = WritingSelection(color: .black, widthIndex: 0)
    private var fountainPen = WritingSelection(color: .black, widthIndex: 0)
    private var marker = WritingSelection(color: .yellow, widthIndex: 0)

    private(set) var activeMode: CanvasMode = .writing(.ballpen)
    private(set) var lastWritingTool: WritingTool = .ballpen
    /// The pen the toolbar's pen button switches to: the ballpen or fountain pen used last.
    private(set) var lastPenTool: WritingTool = .ballpen
    private var modeBeforeEraser: CanvasMode?
    var returnToWritingAfterErase = true

    var eraserKind: EraserKind = .deleteLine
    var classicWidthIndex = 1
    var deleteLineWidthIndex = 1
    let deleteLineWidths: [CGFloat] = [24, 44, 88]
    var eraserWidthIndex: Int { eraserKind == .classic ? classicWidthIndex : deleteLineWidthIndex }
    var eraserWidth: CGFloat { eraserKind == .classic ? classicWidths[classicWidthIndex] : deleteLineWidths[deleteLineWidthIndex] }
    let classicWidths: [CGFloat] = [32, 55, 110]

    func isColorAvailable(_ color: InkColor) -> Bool {
        guard case .writing(let tool) = activeMode else { return false }
        return tool.colors.contains(color)
    }

    var isWidthAvailable: Bool {
        switch activeMode {
        case .writing: true
        case .eraser: true
        case .lasso: false
        }
    }

    mutating func activateWriting(_ tool: WritingTool) {
        lastWritingTool = tool
        if tool != .marker { lastPenTool = tool }
        activeMode = .writing(tool)
        modeBeforeEraser = nil
    }

    mutating func activateEraser() {
        if activeMode != .eraser { modeBeforeEraser = activeMode }
        activeMode = .eraser
    }

    mutating func activateLasso() {
        activeMode = .lasso
        modeBeforeEraser = nil
    }

    mutating func togglePencilEraser() {
        if activeMode == .eraser {
            activeMode = modeBeforeEraser ?? .writing(lastWritingTool)
            modeBeforeEraser = nil
        } else {
            activateEraser()
        }
    }

    mutating func didEndUsingTool() {
        if activeMode == .eraser && returnToWritingAfterErase {
            activeMode = .writing(lastWritingTool)
            modeBeforeEraser = nil
        }
    }

    func selection(for tool: WritingTool) -> WritingSelection {
        switch tool {
        case .ballpen: ballpen
        case .fountainPen: fountainPen
        case .marker: marker
        }
    }

    mutating func selectColor(_ color: InkColor, for tool: WritingTool) {
        guard tool.colors.contains(color) else { return }
        switch tool {
        case .ballpen: ballpen.color = color
        case .fountainPen: fountainPen.color = color
        case .marker: marker.color = color
        }
    }

    mutating func selectWidth(_ index: Int, for tool: WritingTool) {
        guard tool.widths.indices.contains(index) else { return }
        switch tool {
        case .ballpen: ballpen.widthIndex = index
        case .fountainPen: fountainPen.widthIndex = index
        case .marker: marker.widthIndex = index
        }
    }

    mutating func selectDeleteLineWidth(_ index: Int) {
        guard deleteLineWidths.indices.contains(index) else { return }
        deleteLineWidthIndex = index
    }

    mutating func selectClassicWidth(_ index: Int) {
        guard classicWidths.indices.contains(index) else { return }
        classicWidthIndex = index
    }
}
