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
        expect(settings.selection(for: .ballpen).widthIndex == 1, "default ballpen width should be regular")
        expect(settings.returnToWritingAfterErase, "return to writing should default on")
        expect(settings.eraserKind == .deleteLine, "default eraser should be Delete Line")

        expect(WritingTool.ballpen.colors == [.black, .blue, .green, .red], "ballpen palette order")
        expect(WritingTool.fountainPen.colors == [.black, .blue, .green, .red], "fountain pen palette order")
        expect(WritingTool.marker.colors == [.yellow, .red, .blue, .green], "marker palette order")
        expect(InkColor.allCases == [.black, .blue, .green, .red, .yellow], "stable swatch order")
        expect(WritingTool.allCases.map(\.inkType) == [.monoline, .fountainPen, .marker], "native ink type mapping")

        for tool in WritingTool.allCases {
            settings.activateWriting(tool)
            for color in InkColor.allCases {
                expect(settings.isColorAvailable(color) == tool.colors.contains(color), "\(tool.name) color availability for \(color)")
            }
            expect(settings.isWidthAvailable, "widths should be available for \(tool.name)")
        }

        settings.activateEraser()
        expect(!settings.isWidthAvailable, "width should be unavailable for Delete Line eraser")
        for color in InkColor.allCases {
            expect(!settings.isColorAvailable(color), "color should be unavailable for Delete Line eraser")
        }
        settings.eraserKind = .classic
        expect(settings.isWidthAvailable, "width should be available for Classic eraser")
        for color in InkColor.allCases {
            expect(!settings.isColorAvailable(color), "color should be unavailable for Classic eraser")
        }
        settings.activateMove()
        expect(!settings.isWidthAvailable, "width should be unavailable in Move mode")
        for color in InkColor.allCases {
            expect(!settings.isColorAvailable(color), "color should be unavailable in Move mode")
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
        expect(settings.classicWidths.allSatisfy { eraserRange.contains($0) }, "Classic eraser widths should fit PencilKit validWidthRange \(eraserRange)")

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

        settings.returnToWritingAfterErase = false
        settings.activateEraser()
        settings.didEndUsingTool()
        expect(settings.activeMode == .eraser, "auto-return off should stay erasing")

        settings.activateMove()
        settings.didEndUsingTool()
        expect(settings.activeMode == .move, "tool end should not change Move mode")
        settings.activateWriting(.fountainPen)
        let fountainSelection = settings.selection(for: .fountainPen)
        settings.didEndUsingTool()
        expect(settings.activeMode == .writing(.fountainPen), "tool end should not change writing mode")
        expect(settings.selection(for: .fountainPen).color == fountainSelection.color && settings.selection(for: .fountainPen).widthIndex == fountainSelection.widthIndex, "tool end should preserve writing selection")

        print("PASS: defaults, palettes, independent selections, validation, native widths, eraser return, and mode isolation")
    }
}
