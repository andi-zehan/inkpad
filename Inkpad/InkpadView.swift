import PencilKit
import SwiftUI

struct InkpadView: View {
    @ObservedObject var model: InkpadModel

    var body: some View {
        ZStack {
            CanvasView(model: model)
                .ignoresSafeArea()
            if model.hasUnreadableDrawing {
                Text("Saved drawing could not be opened. Editing is paused to protect it.")
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .padding(16)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                    .padding(24)
            }
        }
        .overlay(alignment: .top) {
            VStack(spacing: 8) {
                toolbar
                if let strip = model.openStrip {
                    optionStrip(strip)
                }
            }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 8)
                .padding(.top, 8)
        }
        .alert("Inkpad", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .preferredColorScheme(.light)
    }

    private var toolbar: some View {
        ViewThatFits(in: .horizontal) {
            toolbarContent(compact: false)
            toolbarContent(compact: true)
        }
        .padding(7)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 19, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 19, style: .continuous)
                .strokeBorder(.black.opacity(0.06), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.09), radius: 12, y: 4)
    }

    private func toolbarContent(compact: Bool) -> some View {
        HStack(spacing: compact ? 0 : 5) {
            Button {
                model.tapWritingTool()
            } label: {
                writingIcon(model.writingTool)
                    .frame(width: 44, height: 44)
                    .foregroundStyle(model.mode == .writing(model.writingTool) ? .white : .primary)
                    .background(model.mode == .writing(model.writingTool) ? Color(red: 0.13, green: 0.20, blue: 0.30) : .clear, in: RoundedRectangle(cornerRadius: 12))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(model.writingTool.name), tool options")
            .accessibilityAddTraits(model.mode == .writing(model.writingTool) ? .isSelected : [])

            toolButton("Eraser options", symbol: model.settings.eraserKind == .deleteLine ? "eraser.line.dashed" : "eraser", selected: model.mode == .eraser) {
                model.tapEraser()
            }
            toolButton("Move page", symbol: "hand.draw", selected: model.mode == .move) {
                model.selectMove()
            }

            if !compact { divider }

            Button { model.toggleStrip(.colors) } label: {
                Circle()
                    .fill(Color(uiColor: model.writingSelection.color.uiColor(for: model.writingTool)))
                    .frame(width: 22, height: 22)
                    .frame(width: 44, height: 44)
                    .opacity(colorAvailable ? 1 : 0.58)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!colorAvailable)
            .overlay { if !colorAvailable { UnavailableSlash().allowsHitTesting(false) } }
            .accessibilityLabel("\(model.writingSelection.color.name) ink, color options")
            .accessibilityValue(colorAvailable ? "Available" : "Unavailable")
            widthButton(index: selectedWidthIndex)

            if !compact { divider }

            if compact {
                Menu {
                    Button("Undo", systemImage: "arrow.uturn.backward") { model.undo() }
                        .disabled(!model.canUndo)
                    Button("Redo", systemImage: "arrow.uturn.forward") { model.redo() }
                        .disabled(!model.canRedo)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 18, weight: .medium))
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Undo and redo")
            } else {
                toolButton("Undo", symbol: "arrow.uturn.backward", selected: false) { model.undo() }
                    .disabled(!model.canUndo)
                toolButton("Redo", symbol: "arrow.uturn.forward", selected: false) { model.redo() }
                    .disabled(!model.canRedo)
            }
        }
    }

    private func widthButton(index: Int) -> some View {
        Button { model.toggleStrip(.widths) } label: {
            Capsule()
                .fill(Color.primary)
                .frame(width: 24, height: [2.5, 5, 8][index])
                .frame(width: 44, height: 44)
                .opacity(model.settings.isWidthAvailable ? 1 : 0.58)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!model.settings.isWidthAvailable)
        .overlay { if !model.settings.isWidthAvailable { UnavailableSlash().allowsHitTesting(false) } }
        .accessibilityLabel("Stroke width, \(["Fine", "Regular", "Bold"][index]), width options")
        .accessibilityValue(model.settings.isWidthAvailable ? "Available" : "Unavailable")
    }

    @ViewBuilder
    private func optionStrip(_ strip: InkpadModel.OptionStrip) -> some View {
        Group {
            switch strip {
            case .tools:
                HStack(spacing: 4) {
                    ForEach(WritingTool.allCases) { tool in
                        Button {
                            model.selectWritingTool(tool)
                        } label: {
                            VStack(spacing: 3) {
                                writingIcon(tool).frame(height: 23)
                                Text(tool.name).font(.system(size: 11, weight: .medium)).lineLimit(1)
                            }
                            .frame(width: 84, height: 55)
                            .background(model.writingTool == tool ? Color.blue.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 11))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(tool.name)
                        .accessibilityAddTraits(model.writingTool == tool ? .isSelected : [])
                    }
                }
            case .colors:
                HStack(spacing: 4) {
                    ForEach(InkColor.allCases) { color in
                        Button { model.selectColor(color) } label: {
                            Circle()
                                .fill(Color(uiColor: color.uiColor(for: model.writingTool)))
                                .frame(width: 24, height: 24)
                                .frame(width: 52, height: 52)
                                .overlay {
                                    Circle()
                                        .strokeBorder(model.writingSelection.color == color ? Color.primary : .clear, lineWidth: 2)
                                        .frame(width: 34, height: 34)
                                }
                                .opacity(model.settings.isColorAvailable(color) ? 1 : 0.58)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!model.settings.isColorAvailable(color))
                        .overlay { if !model.settings.isColorAvailable(color) { UnavailableSlash().allowsHitTesting(false) } }
                        .accessibilityLabel("\(color.name) ink")
                        .accessibilityValue(model.settings.isColorAvailable(color) ? "Available" : "Unavailable")
                        .accessibilityAddTraits(model.writingSelection.color == color ? .isSelected : [])
                    }
                }
            case .widths:
                HStack(spacing: 4) {
                    ForEach(0..<3) { index in
                        Button { model.selectWidth(index) } label: {
                            VStack(spacing: 5) {
                                Capsule().fill(Color.primary).frame(width: 30, height: [2.5, 5, 8][index])
                                Text(["Fine", "Regular", "Bold"][index]).font(.system(size: 11, weight: .medium))
                            }
                            .frame(width: 73, height: 52)
                            .background(selectedWidthIndex == index ? Color.blue.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 11))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(["Fine", "Regular", "Bold"][index]) width")
                        .accessibilityAddTraits(selectedWidthIndex == index ? .isSelected : [])
                    }
                }
            case .eraser:
                VStack(spacing: 4) {
                    HStack(spacing: 4) {
                        ForEach(EraserKind.allCases) { kind in
                            Button { model.selectEraserKind(kind) } label: {
                                VStack(spacing: 3) {
                                    Image(systemName: kind == .deleteLine ? "eraser.line.dashed" : "eraser")
                                        .font(.system(size: 19, weight: .medium))
                                        .frame(height: 23)
                                    Text(kind.name).font(.system(size: 11, weight: .medium))
                                }
                                .frame(width: 84, height: 55)
                                .background(model.settings.eraserKind == kind ? Color.blue.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 11))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(model.settings.eraserKind == kind ? .isSelected : [])
                        }
                    }
                    Toggle("Return to \(model.writingTool.name)", isOn: Binding(
                        get: { model.returnToWritingAfterErase },
                        set: { model.setReturnToWritingAfterErase($0) }
                    ))
                    .font(.system(size: 12))
                    .toggleStyle(CheckmarkToggleStyle())
                    .accessibilityLabel("Return to \(model.writingTool.name) after one eraser stroke")
                }
            }
        }
        .padding(7)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(.black.opacity(0.06), lineWidth: 1) }
        .shadow(color: .black.opacity(0.09), radius: 10, y: 4)
    }

    private var selectedWidthIndex: Int {
        model.mode == .eraser ? model.settings.classicWidthIndex : model.writingSelection.widthIndex
    }

    private var colorAvailable: Bool { model.settings.isColorAvailable(model.writingSelection.color) }

    @ViewBuilder
    private func writingIcon(_ tool: WritingTool) -> some View {
        switch tool {
        case .ballpen:
            Image(systemName: "pencil.tip").font(.system(size: 19, weight: .medium))
        case .fountainPen:
            FountainNibIcon().frame(width: 22, height: 22)
        case .marker:
            Image(systemName: "highlighter").font(.system(size: 19, weight: .medium))
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(.primary.opacity(0.12))
            .frame(width: 1, height: 24)
            .padding(.horizontal, 3)
    }

    private func toolButton(_ title: String, symbol: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .medium))
                .frame(width: 44, height: 44)
                .foregroundStyle(selected ? Color.white : Color.primary)
                .background(selected ? Color(red: 0.13, green: 0.20, blue: 0.30) : .clear, in: RoundedRectangle(cornerRadius: 12))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct FountainNibIcon: View {
    var body: some View {
        ZStack {
            Path { path in
                path.move(to: CGPoint(x: 4, y: 2))
                path.addLine(to: CGPoint(x: 18, y: 2))
                path.addLine(to: CGPoint(x: 20, y: 12))
                path.addLine(to: CGPoint(x: 11, y: 21))
                path.addLine(to: CGPoint(x: 2, y: 12))
                path.closeSubpath()
                path.move(to: CGPoint(x: 11, y: 11))
                path.addLine(to: CGPoint(x: 11, y: 20))
            }
            .stroke(.foreground, style: StrokeStyle(lineWidth: 1.7, lineJoin: .round))
            Circle().fill(.foreground).frame(width: 3.5, height: 3.5).offset(y: -2)
        }
    }
}

private struct CheckmarkToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 7) {
                Image(systemName: configuration.isOn ? "checkmark.square.fill" : "square")
                    .font(.system(size: 19))
                configuration.label
            }
            .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityValue(configuration.isOn ? "Checked" : "Unchecked")
    }
}

private struct UnavailableSlash: View {
    var body: some View {
        ZStack {
            slash.stroke(Color.white, style: StrokeStyle(lineWidth: 4, lineCap: .round))
            slash.stroke(Color(red: 0.13, green: 0.20, blue: 0.30), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        }
        .frame(width: 30, height: 30)
        .accessibilityHidden(true)
    }

    private var slash: Path {
        Path { path in
            path.move(to: CGPoint(x: 3, y: 27))
            path.addLine(to: CGPoint(x: 27, y: 3))
        }
    }
}

private struct CanvasView: UIViewRepresentable {
    let model: InkpadModel

    func makeUIView(context: Context) -> CanvasContainerUIView {
        let container = CanvasContainerUIView(canvas: model.canvas)
        model.gridView = container.grid
        return container
    }

    func updateUIView(_ uiView: CanvasContainerUIView, context: Context) {}
}

private final class CanvasContainerUIView: UIView {
    let canvas: PKCanvasView
    let grid = GridUIView()

    init(canvas: PKCanvasView) {
        self.canvas = canvas
        super.init(frame: .zero)
        addSubview(canvas)
        addSubview(grid)
        grid.pageOffset = canvas.contentOffset
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        canvas.frame = bounds
        grid.frame = bounds
        grid.pageOffset = canvas.contentOffset
    }
}

final class GridUIView: UIView {
    var pageOffset: CGPoint = .zero {
        didSet { if pageOffset != oldValue { setNeedsDisplay() } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let pixel = 1 / contentScaleFactor
        let spacing: CGFloat = 28
        context.setStrokeColor(UIColor(red: 0.55, green: 0.64, blue: 0.72, alpha: 0.28).cgColor)
        context.setLineWidth(pixel)
        var x = -pageOffset.x.truncatingRemainder(dividingBy: spacing)
        while x <= bounds.width {
            let aligned = (x / pixel).rounded() * pixel + pixel / 2
            context.move(to: CGPoint(x: aligned, y: 0))
            context.addLine(to: CGPoint(x: aligned, y: bounds.height))
            x += spacing
        }
        var y = -pageOffset.y.truncatingRemainder(dividingBy: spacing)
        while y <= bounds.height {
            let aligned = (y / pixel).rounded() * pixel + pixel / 2
            context.move(to: CGPoint(x: 0, y: aligned))
            context.addLine(to: CGPoint(x: bounds.width, y: aligned))
            y += spacing
        }
        context.strokePath()
    }
}
