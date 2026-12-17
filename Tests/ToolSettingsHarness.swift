// Run with: swiftc -module-cache-path /private/tmp/inkpad-swift-module-cache Inkpad/ToolSettings.swift Tests/ToolSettingsHarness.swift -framework PencilKit -o /private/tmp/inkpad-tool-settings-check && /private/tmp/inkpad-tool-settings-check
import Foundation
import PencilKit

func expect(_ condition: Bool, _ message: String) {
    guard condition else {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

@main
enum ToolSettingsHarness {
    static func main() {
        var settings = ToolSettings()
        expect(settings.activeMode == .writing(.ballpen), "default mode should be ballpen")
        expect(settings.lastWritingTool == .ballpen, "default writing tool should be ballpen")
        expect(settings.selection(for: .ballpen).color == .black, "default ballpen color should be black")
        expect(settings.selection(for: .ballpen).widthIndex == 0, "default ballpen width should be fine")
        expect(WritingTool.ballpen.widths[0] == 2, "fine ballpen width should be 2")
        expect(WritingTool.fountainPen.widths[0] == 4, "fine fountain pen width should be 4")
        expect(settings.selection(for: .fountainPen).widthIndex == 0 && WritingTool.fountainPen.widths[settings.selection(for: .fountainPen).widthIndex] == 4, "default fountain pen should use fine width")
        expect(settings.returnToWritingAfterErase, "return to writing should default on")
        expect(settings.eraserKind == .deleteLine, "default eraser should be Delete Line")
        expect(settings.deleteLineWidths == [24, 44, 88], "Delete Line widths should be 24, 44, and 88")
        expect(settings.classicWidths == [32, 55, 110], "Classic widths should be 32, 55, and 110")
        expect(settings.deleteLineWidthIndex == 1 && settings.eraserWidth == 44, "Delete Line should default to its medium width")
        settings.eraserKind = .classic
        expect(settings.classicWidthIndex == 1 && settings.eraserWidth == 55, "Classic should default to its medium width")
        settings.eraserKind = .deleteLine

        expect(WritingTool.ballpen.colors == [.black, .blue, .cyan, .green, .lightGreen, .red, .yellow, .white], "ballpen palette order")
        expect(WritingTool.fountainPen.colors == WritingTool.ballpen.colors, "fountain pen shares the ballpen palette")
        expect(WritingTool.marker.colors == [.yellow, .red, .blue, .green], "marker palette order")
        expect(InkColor.allCases == [.black, .blue, .cyan, .green, .lightGreen, .red, .yellow, .white], "stable swatch order")
        expect(WritingTool.marker.widths == [40, 50, 60], "marker widths step up to PencilKit's 60 maximum")
        expect(settings.selection(for: .marker).widthIndex == 0, "marker defaults to its thinnest width")
        expect(WritingTool.allCases.map(\.inkType) == [.monoline, .fountainPen, .marker], "native ink type mapping")

        for tool in WritingTool.allCases {
            settings.activateWriting(tool)
            for color in InkColor.allCases {
                expect(settings.isColorAvailable(color) == tool.colors.contains(color), "\(tool.name) color availability for \(color)")
            }
            expect(settings.isWidthAvailable, "widths should be available for \(tool.name)")
        }

        settings.activateEraser()
        expect(settings.isWidthAvailable, "width should be available for Delete Line eraser")
        for color in InkColor.allCases {
            expect(!settings.isColorAvailable(color), "color should be unavailable for Delete Line eraser")
        }
        settings.eraserKind = .classic
        settings.selectDeleteLineWidth(2)
        settings.selectClassicWidth(0)
        expect(settings.eraserWidthIndex == 0 && settings.eraserWidth == settings.classicWidths[0], "Classic width selection should be independent")
        settings.eraserKind = .deleteLine
        expect(settings.eraserWidthIndex == 2 && settings.eraserWidth == 88, "Delete Line width selection should be independent")
        settings.selectDeleteLineWidth(0)
        settings.eraserKind = .classic
        expect(settings.eraserWidthIndex == 0, "switching eraser kinds should preserve Classic width")
        settings.eraserKind = .deleteLine
        expect(settings.eraserWidthIndex == 0, "switching eraser kinds should preserve Delete Line width")
        settings.selectDeleteLineWidth(-1)
        expect(settings.deleteLineWidthIndex == 0, "invalid Delete Line width should be ignored")
        settings.eraserKind = .classic
        expect(settings.isWidthAvailable, "width should be available for Classic eraser")
        for color in InkColor.allCases {
            expect(!settings.isColorAvailable(color), "color should be unavailable for Classic eraser")
        }
        settings.activateLasso()
        expect(!settings.isWidthAvailable, "width should be unavailable in Lasso mode")
        for color in InkColor.allCases {
            expect(!settings.isColorAvailable(color), "color should be unavailable in Lasso mode")
        }
        settings.eraserKind = .deleteLine
        settings.activateWriting(.ballpen)

        settings.selectColor(.blue, for: .ballpen)
        settings.selectWidth(2, for: .ballpen)
        settings.selectColor(.green, for: .fountainPen)
        settings.selectWidth(0, for: .fountainPen)
        settings.selectColor(.red, for: .marker)
        settings.selectWidth(2, for: .marker)
        expect(settings.selection(for: .ballpen).color == .blue && settings.selection(for: .ballpen).widthIndex == 2, "ballpen color and width should persist independently")
        expect(settings.selection(for: .fountainPen).color == .green && settings.selection(for: .fountainPen).widthIndex == 0, "fountain pen color and width should persist independently")
        expect(settings.selection(for: .marker).color == .red && settings.selection(for: .marker).widthIndex == 2, "marker color and width should persist independently")

        for tool in WritingTool.allCases {
            let before = settings.selection(for: tool)
            if let invalidColor = InkColor.allCases.first(where: { !tool.colors.contains($0) }) {
                settings.selectColor(invalidColor, for: tool)
            }
            settings.selectWidth(-1, for: tool)
            settings.selectWidth(tool.widths.count, for: tool)
            let after = settings.selection(for: tool)
            expect(after.color == before.color && after.widthIndex == before.widthIndex, "invalid \(tool.name) options should not change its selection")
        }

        for tool in WritingTool.allCases {
            let range = tool.inkType.validWidthRange
            expect(tool.widths.count == 3, "\(tool.name) should provide three width choices")
            expect(tool.widths.allSatisfy { range.contains($0) }, "\(tool.name) widths should fit PencilKit validWidthRange \(range)")
            for width in tool.widths {
                let nativeTool = PKInkingTool(tool.inkType, color: .black, width: width)
                expect(nativeTool.width == width, "PencilKit should retain \(tool.name) width \(width)")
            }
        }
        expect(settings.classicWidths.count == 3, "Classic eraser should provide three widths")
        let eraserRange = PKEraserTool.EraserType.fixedWidthBitmap.validWidthRange
        expect(settings.classicWidths.prefix(2).allSatisfy { eraserRange.contains($0) }, "default Classic widths should fit PencilKit validWidthRange \(eraserRange)")
        expect(settings.classicWidths[2] == 110, "custom largest Classic width should remain 110 even though it exceeds PencilKit's native range")

        settings.selectClassicWidth(2)
        settings.selectClassicWidth(-1)
        settings.selectClassicWidth(settings.classicWidths.count)
        expect(settings.classicWidthIndex == 2, "invalid Classic widths should preserve the last valid choice")

        settings.activateWriting(.marker)
        let markerSelection = settings.selection(for: .marker)
        settings.activateEraser()
        expect(settings.eraserKind == .deleteLine, "default Delete Line kind should persist on erase activation")
        settings.didEndUsingTool()
        expect(settings.activeMode == .writing(.marker), "one erase should return to the last writing tool when enabled")
        expect(settings.lastWritingTool == .marker, "auto-return should preserve the active writing tool")
        expect(settings.selection(for: .marker).color == markerSelection.color && settings.selection(for: .marker).widthIndex == markerSelection.widthIndex, "auto-return should restore the exact marker selection")

        // The marker has its own button; the pen button keeps the last pen.
        expect(WritingTool.pens == [.ballpen, .fountainPen], "the pen button offers only the pens")
        settings.activateWriting(.fountainPen)
        settings.activateWriting(.marker)
        expect(settings.lastPenTool == .fountainPen, "using the marker should keep the last pen")
        settings.activateWriting(settings.lastPenTool)
        expect(settings.activeMode == .writing(.fountainPen), "the pen button should return to the last pen")
        settings.activateWriting(.ballpen)
        expect(settings.lastPenTool == .ballpen, "choosing a pen should update the last pen")

        // Apple Pencil toggles should return to the exact mode that was active
        // before erasing, including Lasso, while preserving all tool options.
        settings.selectColor(.blue, for: .ballpen)
        settings.selectWidth(2, for: .ballpen)
        settings.selectClassicWidth(2)
        settings.returnToWritingAfterErase = true
        settings.activateWriting(.ballpen)
        settings.togglePencilEraser()
        expect(settings.activeMode == .eraser, "Pencil toggle from writing should enter eraser mode")
        settings.togglePencilEraser()
        expect(settings.activeMode == .writing(.ballpen), "Pencil toggle should restore the previous writing tool")
        expect(settings.selection(for: .ballpen).color == .blue && settings.selection(for: .ballpen).widthIndex == 2, "Pencil toggle should preserve writing options")
        expect(settings.classicWidthIndex == 2, "Pencil toggle should preserve Classic eraser width")

        settings.activateLasso()
        expect(!settings.isWidthAvailable, "width should be unavailable in Lasso mode")
        settings.togglePencilEraser()
        settings.togglePencilEraser()
        expect(settings.activeMode == .lasso, "Pencil toggle should restore Lasso mode")
        settings.activateLasso()
        settings.activateEraser()
        settings.didEndUsingTool()
        expect(settings.activeMode == .writing(.ballpen), "Delete Line completion after Lasso should return to last writing tool")

        settings.activateWriting(.fountainPen)
        settings.returnToWritingAfterErase = false
        settings.togglePencilEraser()
        settings.didEndUsingTool()
        expect(settings.activeMode == .eraser, "manual Pencil erasing should stay active when auto-return is off")
        settings.togglePencilEraser()
        expect(settings.activeMode == .writing(.fountainPen), "manual Pencil toggle should return to the previous writing tool")
        expect(settings.selection(for: .fountainPen).color == .green && settings.selection(for: .fountainPen).widthIndex == 0, "manual Pencil toggle should preserve the writing selection")

        settings.returnToWritingAfterErase = false
        settings.activateEraser()
        settings.didEndUsingTool()
        expect(settings.activeMode == .eraser, "auto-return off should stay erasing")

        settings.activateLasso()
        settings.didEndUsingTool()
        expect(settings.activeMode == .lasso, "tool end should not change Lasso mode")
        settings.activateWriting(.fountainPen)
        let fountainSelection = settings.selection(for: .fountainPen)
        settings.didEndUsingTool()
        expect(settings.activeMode == .writing(.fountainPen), "tool end should not change writing mode")
        expect(settings.selection(for: .fountainPen).color == fountainSelection.color && settings.selection(for: .fountainPen).widthIndex == fountainSelection.widthIndex, "tool end should preserve writing selection")

        print("PASS: defaults, palettes, independent selections, validation, native widths, eraser return, and mode isolation")
    }
}
