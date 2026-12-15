import Foundation
import PencilKit

enum WritingTool: String, CaseIterable, Identifiable {
    case ballpen, fountainPen, marker

    var id: String { rawValue }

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
        self == .marker ? [.yellow, .red, .blue, .green] : [.black, .blue, .green, .red]
    }

    var widths: [CGFloat] {
        switch self {
        case .ballpen: [1, 2, 3.5]
        case .fountainPen: [2, 4, 7]
        case .marker: [12, 20, 32]
        }
    }
}

enum InkColor: String, CaseIterable, Identifiable {
    case black, blue, green, red, yellow

    var id: String { rawValue }

    var name: String { rawValue.capitalized }
}

enum EraserKind: String, CaseIterable, Identifiable {
    case deleteLine, classic

    var id: String { rawValue }
    var name: String { self == .deleteLine ? "Delete Line" : "Classic" }
}

enum CanvasMode: Equatable {
    case writing(WritingTool), eraser, move
}

struct ToolSettings {
    struct WritingSelection {
        var color: InkColor
        var widthIndex: Int
    }

    private var ballpen = WritingSelection(color: .black, widthIndex: 1)
    private var fountainPen = WritingSelection(color: .black, widthIndex: 1)
    private var marker = WritingSelection(color: .yellow, widthIndex: 1)

    private(set) var activeMode: CanvasMode = .writing(.ballpen)
    private(set) var lastWritingTool: WritingTool = .ballpen
    var returnToWritingAfterErase = true

    var eraserKind: EraserKind = .deleteLine
    var classicWidthIndex = 1
    let classicWidths: [CGFloat] = [17, 32, 55]

    func isColorAvailable(_ color: InkColor) -> Bool {
        guard case .writing(let tool) = activeMode else { return false }
        return tool.colors.contains(color)
    }

    var isWidthAvailable: Bool {
        switch activeMode {
        case .writing: true
        case .eraser: eraserKind == .classic
        case .move: false
        }
    }

    mutating func activateWriting(_ tool: WritingTool) {
        lastWritingTool = tool
        activeMode = .writing(tool)
    }

    mutating func activateEraser() { activeMode = .eraser }
    mutating func activateMove() { activeMode = .move }

    mutating func didEndUsingTool() {
        if activeMode == .eraser && returnToWritingAfterErase {
            activeMode = .writing(lastWritingTool)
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

    mutating func selectClassicWidth(_ index: Int) {
        guard classicWidths.indices.contains(index) else { return }
        classicWidthIndex = index
    }
}
