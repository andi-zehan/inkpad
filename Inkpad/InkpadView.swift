import PencilKit
import PhotosUI
import SwiftUI

struct InkpadView: View {
    @ObservedObject var model: InkpadModel
    @StateObject private var editor = EditorState()
    @Namespace private var glassNamespace

    var body: some View {
        ZStack {
            CanvasView(model: model, awaitingPastePoint: editor.awaitingPastePoint, onTap: { point in
                if editor.awaitingPastePoint { model.paste(at: point); editor.awaitingPastePoint = false }
                else { model.selectPhoto(at: point) }
            })
                .ignoresSafeArea()
            if model.hasUnreadableDrawing {
                Text("Saved drawing could not be opened. Editing is paused to protect it.")
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .padding(16)
                    .panelBackground(RoundedRectangle(cornerRadius: 16))
                    .padding(24)
            }
        }
        .overlay(alignment: .top) {
            GlassGroup(spacing: 8) {
                VStack(spacing: 8) {
                    toolbar
                    if let strip = model.openStrip { optionStrip(strip) }
                    if model.mode == .lasso && model.openStrip != .clearPage { selectionBar }
                    if editor.awaitingPastePoint && model.openStrip != .clearPage { Text("Tap where you want to paste with Apple Pencil")
                        .font(.system(size: 13, weight: .medium))
                        .padding(9)
                        .panelBackground(Capsule(), id: "paste", in: glassNamespace) }
                }
            }
                // Animating these lets the glass strips flow out of the toolbar and back.
                .animation(.smooth(duration: 0.35), value: model.openStrip)
                .animation(.smooth(duration: 0.35), value: model.mode == .lasso)
                .animation(.smooth(duration: 0.35), value: editor.awaitingPastePoint)
                .disabled(model.hasUnreadableDrawing)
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
        .onChange(of: editor.pickedPhoto) { _, item in
            guard let item else { return }
            Task {
                guard let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else {
                    await MainActor.run { model.errorMessage = "The selected photo could not be opened."; editor.pickedPhoto = nil }
                    return
                }
                await MainActor.run { model.addPhoto(image, at: nil); editor.pickedPhoto = nil }
            }
        }
        .onChange(of: model.mode) { _, _ in editor.awaitingPastePoint = false }
        .preferredColorScheme(.light)
    }

    private var toolbar: some View {
        ViewThatFits(in: .horizontal) {
            toolbarContent(compact: false)
            toolbarContent(compact: true)
        }
        .padding(7)
        .panelBackground(RoundedRectangle(cornerRadius: 19, style: .continuous), id: "toolbar", in: glassNamespace)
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
            toolButton("Lasso selection", symbol: "lasso", selected: model.mode == .lasso) { model.selectLasso() }
            PhotosPicker(selection: $editor.pickedPhoto, matching: .images) {
                Image(systemName: "photo.badge.plus").font(.system(size: 18, weight: .medium)).frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Insert photo")
            toolButton("Move page", symbol: "hand.draw", selected: model.mode == .move) {
                model.selectMove()
            }

            if !compact { divider }

            Button { model.toggleStrip(.colors) } label: {
                ColorSwatch(color: Color(uiColor: model.writingSelection.color.uiColor(for: model.writingTool)), size: 22)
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
                    Button("Clear Page", systemImage: "trash", role: .destructive) { model.toggleStrip(.clearPage) }
                        .disabled(!model.canClearPage)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 18, weight: .medium))
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("More page actions")
            } else {
                toolButton("Undo", symbol: "arrow.uturn.backward", selected: false) { model.undo() }
                    .disabled(!model.canUndo)
                toolButton("Redo", symbol: "arrow.uturn.forward", selected: false) { model.redo() }
                    .disabled(!model.canRedo)
                toolButton("Clear Page", symbol: "trash", selected: model.openStrip == .clearPage) { model.toggleStrip(.clearPage) }
                    .disabled(!model.canClearPage)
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
        .accessibilityLabel("Stroke width, \(widthNames[index]), width options")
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
                    ForEach(model.writingTool.colors) { color in
                        Button { model.selectColor(color) } label: {
                            ColorSwatch(color: Color(uiColor: color.uiColor(for: model.writingTool)), size: 24)
                                .frame(width: 52, height: 52)
                                .overlay {
                                    Circle()
                                        .strokeBorder(model.writingSelection.color == color ? Color.primary : .clear, lineWidth: 2)
                                        .frame(width: 34, height: 34)
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(color.name) ink")
                        .accessibilityAddTraits(model.writingSelection.color == color ? .isSelected : [])
                    }
                }
            case .widths:
                HStack(spacing: 4) {
                    ForEach(0..<3) { index in
                        Button { model.selectWidth(index) } label: {
                            VStack(spacing: 5) {
                                Capsule().fill(Color.primary).frame(width: 30, height: [2.5, 5, 8][index])
                                Text(widthNames[index]).font(.system(size: 11, weight: .medium))
                            }
                            .frame(width: 73, height: 52)
                            .background(selectedWidthIndex == index ? Color.blue.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 11))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(widthNames[index]) width")
                        .accessibilityAddTraits(selectedWidthIndex == index ? .isSelected : [])
                    }
                }
            case .eraser:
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
                    Toggle("Auto-deselect", isOn: Binding(
                        get: { model.returnToWritingAfterErase },
                        set: { model.setReturnToWritingAfterErase($0) }
                    ))
                    .font(.system(size: 12))
                    .toggleStyle(CheckmarkToggleStyle())
                    .padding(.horizontal, 8)
                    .accessibilityLabel("Return to \(model.writingTool.name) after one eraser stroke")
                }
            case .clearPage:
                VStack(spacing: 8) {
                    Text("Remove all ink and photos? You can undo this action.")
                        .font(.system(size: 13))
                        .multilineTextAlignment(.center)
                    HStack(spacing: 8) {
                        Button("Cancel") { model.openStrip = nil }
                            .buttonStyle(.bordered)
                        Button("Clear Page", role: .destructive) {
                            model.clearPage()
                            editor.awaitingPastePoint = false
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .disabled(!model.canClearPage)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
            }
        }
        .padding(7)
        .panelBackground(RoundedRectangle(cornerRadius: 16), id: "strip", in: glassNamespace)
    }

    private var selectionBar: some View {
        HStack(spacing: 8) {
            if model.selection != nil {
                selectionAction("Cut", "scissors") { model.cutSelection() }
                selectionAction("Copy", "doc.on.doc") { model.copySelection() }
                selectionAction("Duplicate", "plus.square.on.square") { model.duplicateSelection() }
                selectionAction("Delete", "trash") { model.deleteSelection() }
                selectionAction("Deselect", "xmark.circle") { model.clearSelection() }
                Text("Drag to move · Drag corner to resize")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            } else {
                Image(systemName: "lasso").foregroundStyle(.secondary)
                Text("Draw around ink or a photo with Apple Pencil")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            if editor.awaitingPastePoint {
                selectionAction("Cancel", "xmark") { editor.awaitingPastePoint = false }
            } else {
                selectionAction("Paste", "doc.on.clipboard") { editor.awaitingPastePoint = true }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .panelBackground(Capsule(), id: "selection", in: glassNamespace)
    }

    private func selectionAction(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).labelStyle(.titleAndIcon)
                .font(.system(size: 12, weight: .medium))
                .frame(minHeight: 32)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 5)
    }

    private var selectedWidthIndex: Int {
        model.mode == .eraser ? model.settings.eraserWidthIndex : model.writingSelection.widthIndex
    }

    private var widthNames: [String] {
        model.mode == .eraser ? ["Small", "Medium", "Large"] : ["Fine", "Regular", "Bold"]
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

private extension View {
    /// The one look shared by the toolbar and every strip and hint below it: Liquid Glass on
    /// iOS 26 and later (morphing between panels that share a namespace), frosted material before.
    @ViewBuilder
    func panelBackground<S: InsettableShape>(_ shape: S, id: String? = nil, in namespace: Namespace.ID? = nil) -> some View {
        if #available(iOS 26.0, *) {
            if let id, let namespace {
                glassEffect(.regular, in: shape).glassEffectID(id, in: namespace)
            } else {
                glassEffect(.regular, in: shape)
            }
        } else {
            background(.regularMaterial, in: shape)
                .overlay { shape.strokeBorder(.black.opacity(0.07), lineWidth: 1) }
                .shadow(color: .black.opacity(0.09), radius: 10, y: 4)
        }
    }
}

/// Groups glass panels so they can blend and morph into each other (iOS 26 and later).
private struct GlassGroup<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

/// A color dot with a faint rim so light inks (white, yellow) stay visible on the toolbar.
private struct ColorSwatch: View {
    let color: Color
    let size: CGFloat

    var body: some View {
        Circle()
            .fill(color)
            .overlay { Circle().strokeBorder(.black.opacity(0.18), lineWidth: 1) }
            .frame(width: size, height: size)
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
    let awaitingPastePoint: Bool
    let onTap: (CGPoint) -> Void

    func makeUIView(context: Context) -> CanvasContainerUIView {
        let container = CanvasContainerUIView(canvas: model.canvas)
        model.gridView = container.grid
        container.interaction.onLasso = { [weak model] in model?.select(in: $0) }
        container.interaction.onErase = { [weak model] in model?.eraseLines(along: $0) }
        container.interaction.onClassicErase = { [weak model] in model?.eraseClassic(along: $0) }
        container.interaction.onMove = { [weak model] in model?.moveSelection(by: $0) }
        container.interaction.onResize = { [weak model] in model?.resizeSelection(to: $0) }
        container.interaction.onTap = onTap
        container.interaction.onPencilInteractionBegin = { [weak model] in model?.openStrip = nil }
        container.interaction.makeSelectionPreview = { [weak model] in
            guard let model, let selection = model.selection else { return nil }
            return Self.selectionPreview(model: model, selection: selection)
        }
        return container
    }

    private static func selectionPreview(model: InkpadModel, selection: PageSelection) -> UIImage? {
        let bounds = selection.bounds.standardized
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let scale = min(1, 1024 / max(bounds.width, bounds.height))
        let size = CGSize(width: max(1, bounds.width * scale), height: max(1, bounds.height * scale))
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { _ in
            for photo in model.photos where selection.photoIDs.contains(photo.id) {
                let frame = CGRect(x: (photo.frame.minX - bounds.minX) * scale,
                                   y: (photo.frame.minY - bounds.minY) * scale,
                                   width: photo.frame.width * scale, height: photo.frame.height * scale)
                photo.image.draw(in: frame)
            }
            let strokes = model.canvas.drawing.strokes
            let chosen = selection.strokeIndices.compactMap { strokes.indices.contains($0) ? strokes[$0] : nil }
            if !chosen.isEmpty {
                let ink = PKDrawing(strokes: chosen).image(from: bounds, scale: scale)
                ink.draw(in: CGRect(origin: .zero, size: size))
            }
        }
    }

    func updateUIView(_ uiView: CanvasContainerUIView, context: Context) {
        uiView.interaction.onTap = onTap
        uiView.photos = model.photos
        uiView.interaction.selectionBounds = model.selection?.bounds
        uiView.interaction.lineWidth = model.settings.eraserWidth
        uiView.interaction.awaitingPastePoint = awaitingPastePoint
        if model.hasUnreadableDrawing { uiView.interaction.mode = .none }
        else if model.mode == .lasso { uiView.interaction.mode = .lasso }
        else if model.mode == .eraser && model.settings.eraserKind == .deleteLine { uiView.interaction.mode = .deleteLine }
        else if model.mode == .eraser && model.usesCustomClassicEraser { uiView.interaction.mode = .classic }
        else { uiView.interaction.mode = .none }
    }
}

private final class CanvasContainerUIView: UIView {
    let canvas: PKCanvasView
    let grid = GridUIView()
    let interaction = EditorInteractionView()
    private let photoLayer = UIView()
    var photos: [PagePhoto] = [] {
        didSet {
            let unchanged = oldValue.count == photos.count && zip(oldValue, photos).allSatisfy { pair in
                pair.0.id == pair.1.id && pair.0.frame == pair.1.frame && pair.0.image === pair.1.image
            }
            if !unchanged { updatePhotos() }
        }
    }
    private var photoViews: [UUID: UIImageView] = [:]

    init(canvas: PKCanvasView) {
        self.canvas = canvas
        super.init(frame: .zero)
        backgroundColor = UIColor(red: 0.992, green: 0.986, blue: 0.968, alpha: 1)
        photoLayer.isUserInteractionEnabled = false
        addSubview(grid)
        addSubview(photoLayer)
        addSubview(canvas)
        addSubview(interaction)
        grid.onOffsetChanged = { [weak self] offset in
            self?.interaction.pageOffset = offset
            self?.updatePhotoFrames()
        }
        grid.pageOffset = canvas.contentOffset
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        if canvas.frame != bounds { canvas.frame = bounds }
        if grid.frame != bounds { grid.frame = bounds }
        if photoLayer.frame != bounds { photoLayer.frame = bounds }
        if interaction.frame != bounds { interaction.frame = bounds }
        grid.pageOffset = canvas.contentOffset
        updatePhotoFrames()
    }

    private func updatePhotos() {
        let ids = Set(photos.map(\.id))
        for (id, view) in photoViews where !ids.contains(id) { view.removeFromSuperview(); photoViews[id] = nil }
        for photo in photos {
            let view: UIImageView
            if let existing = photoViews[photo.id] { view = existing }
            else {
                view = UIImageView()
                view.contentMode = .scaleToFill
                view.clipsToBounds = true
                photoLayer.addSubview(view)
                photoViews[photo.id] = view
            }
            if view.image !== photo.image { view.image = photo.image }
        }
        let ordered = photos.compactMap { photoViews[$0.id] }
        if photoLayer.subviews != ordered {
            for view in ordered { photoLayer.bringSubviewToFront(view) }
        }
        updatePhotoFrames()
    }

    private func updatePhotoFrames() {
        let offset = grid.pageOffset
        for photo in photos {
            let frame = photo.frame.offsetBy(dx: -offset.x, dy: -offset.y)
            if photoViews[photo.id]?.frame != frame { photoViews[photo.id]?.frame = frame }
        }
    }
}

final class GridUIView: UIView {
    var onOffsetChanged: ((CGPoint) -> Void)?
    var pageOffset: CGPoint = .zero {
        didSet { if pageOffset != oldValue { setNeedsDisplay(); onOffsetChanged?(pageOffset) } }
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

@MainActor private final class EditorState: ObservableObject {
    @Published var pickedPhoto: PhotosPickerItem?
    @Published var awaitingPastePoint = false
}
