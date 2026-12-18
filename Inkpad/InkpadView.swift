import PencilKit
import PhotosUI
import SwiftUI

struct InkpadView: View {
    @ObservedObject var notebook: NotebookModel
    let onClose: () -> Void

    var body: some View {
        NotebookEditorView(notebook: notebook, page: notebook.currentPage, onClose: onClose)
    }
}

private struct NotebookEditorView: View {
    @ObservedObject var notebook: NotebookModel
    @ObservedObject var page: PageModel
    let onClose: () -> Void
    @EnvironmentObject private var library: LibraryModel
    @State private var exportTask: Task<Void, Never>?
    @State private var exportStatus = ""
    @State private var editingTitle = false
    @State private var draftTitle = ""
    @StateObject private var editor = EditorState()
    @Namespace private var glassNamespace
    /// The export strip's last choices, kept across launches. PNG of this page at first.
    @AppStorage("exportFormat2") private var exportFormat = Export.Format.png
    @AppStorage("exportWholeNotebook2") private var exportWholeNotebook = false

    var body: some View {
        ZStack {
            PageStrip(notebook: notebook, page: page, awaitingPastePoint: editor.awaitingPastePoint, onTap: { point in
                if editor.awaitingPastePoint { notebook.paste(at: point, on: page); editor.awaitingPastePoint = false }
                else { page.selectPhoto(at: point) }
            })
                .ignoresSafeArea()
            if page.hasUnreadableDrawing {
                Text("Saved drawing could not be opened. Editing is paused to protect it.")
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .padding(16)
                    .panelBackground(RoundedRectangle(cornerRadius: 16))
                    .padding(24)
            }
        }
        .overlay(alignment: .topLeading) {
            if editor.showsSidebar {
                PageSidebar(notebook: notebook, thumbnails: notebook.thumbnails)
                    .padding(.leading, 8)
                    .padding(.top, 74)
                    .padding(.bottom, 8)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
        }
        .animation(.smooth(duration: 0.3), value: editor.showsSidebar)
        .overlay(alignment: .top) {
            GlassGroup(spacing: 8) {
                VStack(spacing: 8) {
                    toolbar
                    Group {
                        if let strip = notebook.openStrip { optionStrip(strip) }
                        if notebook.mode == .lasso && notebook.openStrip != .clearPage { selectionBar }
                        if editor.awaitingPastePoint && notebook.openStrip != .clearPage { Text("Tap where you want to paste with Apple Pencil")
                            .font(.system(size: 13, weight: .medium))
                            .padding(9)
                            .panelBackground(Capsule(), id: "paste", in: glassNamespace) }
                    }
                    .disabled(page.hasUnreadableDrawing)
                }
            }
                // Animating these lets the glass strips flow out of the toolbar and back.
                .animation(.smooth(duration: 0.35), value: notebook.openStrip)
                .animation(.smooth(duration: 0.35), value: notebook.mode == .lasso)
                .animation(.smooth(duration: 0.35), value: editor.awaitingPastePoint)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 8)
                .padding(.top, 8)
        }
        .allowsHitTesting(exportTask == nil)
        .accessibilityHidden(exportTask != nil)
        .overlay {
            if exportTask != nil {
                ZStack {
                    Color.black.opacity(0.15).ignoresSafeArea()
                    VStack(spacing: 14) {
                        ProgressView(exportStatus)
                        Button("Cancel") { exportTask?.cancel() }.buttonStyle(.bordered)
                    }
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                }
            }
        }
        .onDisappear { exportTask?.cancel() }
        .alert("Notebook name", isPresented: $editingTitle) {
            TextField(notebook.displayName, text: $draftTitle)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                library.rename(.notebook(notebook.notebookID), to: draftTitle)
                if let error = library.errorMessage {
                    notebook.errorMessage = error
                    library.errorMessage = nil
                }
            }
            .disabled(draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || titleTaken)
        } message: {
            if titleTaken { Text("A notebook with this name already exists in this folder.") }
        }
        .alert("Inkpad", isPresented: Binding(
            get: { notebook.errorMessage != nil },
            set: { if !$0 { notebook.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { notebook.errorMessage = nil }
        } message: {
            Text(notebook.errorMessage ?? "")
        }
        .onChange(of: editor.pickedPhoto) { _, item in
            guard let item else { return }
            let targetPageID = page.importID
            Task {
                guard let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else {
                    await MainActor.run { notebook.errorMessage = "The selected photo could not be opened."; editor.pickedPhoto = nil }
                    return
                }
                await MainActor.run { notebook.addPhoto(image, toPageID: targetPageID); editor.pickedPhoto = nil }
            }
        }
        .onChange(of: notebook.mode) { _, _ in editor.awaitingPastePoint = false }
        .preferredColorScheme(.light)
    }

    private var titleTaken: Bool {
        library.isNameTaken(draftTitle, kind: .notebook, in: library.parent(of: notebook.notebookID), excluding: notebook.notebookID)
    }

    private var toolbar: some View {
        ViewThatFits(in: .horizontal) {
            toolbarPanels(compact: false)
            toolbarPanels(compact: true)
            ScrollView(.horizontal, showsIndicators: false) {
                toolbarPanels(compact: true)
            }
            .scrollClipDisabled()
            .frame(height: 58)
        }
    }

    private func toolbarPanels(compact: Bool) -> some View {
        HStack(spacing: 12) {
            toolbarPanel("Notebook", id: "notebook") {
                HStack(spacing: compact ? 0 : 5) {
                    // Always available, so a notebook that can't be opened can still be left.
                    toolButton("Library", symbol: "folder", selected: false) { onClose() }
                    toolButton("Pages", symbol: "sidebar.leading", selected: editor.showsSidebar) {
                        notebook.openStrip = nil
                        editor.showsSidebar.toggle()
                    }
                    .disabled(page.hasUnreadableDrawing)
                    if !compact {
                        toolButton("Style", symbol: "paintpalette", selected: notebook.openStrip == .style) {
                            notebook.toggleStrip(.style)
                        }
                        .accessibilityIdentifier("styleOptions")
                        .disabled(page.hasUnreadableDrawing)
                        toolButton("Export", symbol: "arrow.up.doc", selected: notebook.openStrip == .export) {
                            notebook.toggleStrip(.export)
                        }
                        .accessibilityIdentifier("exportOptions")
                        .disabled(!notebook.canExportCurrentPage)
                    }
                }
            }
            toolbarPanel("Writing", id: "writing") {
                HStack(spacing: compact ? 0 : 5) { writingActions }
                    .disabled(page.hasUnreadableDrawing)
            }
            toolbarPanel("Edits", id: "edits") {
                HStack(spacing: compact ? 0 : 5) { editActions(compact: compact) }
                    .disabled(page.hasUnreadableDrawing)
            }
        }
    }

    private func toolbarPanel<Content: View>(_ title: String, id: String, @ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(7)
            .overlay(alignment: .top) {
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.75))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(.regularMaterial, in: Capsule())
                    .offset(y: -7)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .panelBackground(RoundedRectangle(cornerRadius: 19, style: .continuous), id: id, in: glassNamespace)
    }

    @ViewBuilder
    private var writingActions: some View {
        writingToolButton(notebook.penTool, label: "\(notebook.penTool.name), pen options") { notebook.tapPen() }
        writingToolButton(.marker, label: "Marker") { notebook.tapMarker() }

        Button { notebook.toggleStrip(.colors) } label: {
            ColorSwatch(color: Color(uiColor: notebook.writingSelection.color.uiColor(for: notebook.writingTool)), size: 22)
                .frame(width: 44, height: 44)
                .opacity(colorAvailable ? 1 : 0.58)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!colorAvailable)
        .overlay { if !colorAvailable { UnavailableSlash().allowsHitTesting(false) } }
        .accessibilityLabel("\(notebook.writingSelection.color.name) ink, color options")
        .accessibilityValue(colorAvailable ? "Available" : "Unavailable")
        widthButton(index: selectedWidthIndex)
        toolButton("Eraser options", symbol: notebook.settings.eraserKind == .deleteLine ? "eraser.line.dashed" : "eraser", selected: notebook.mode == .eraser) {
            notebook.tapEraser()
        }
        toolButton("Lasso selection", symbol: "lasso", selected: notebook.mode == .lasso) { notebook.selectLasso() }
        PhotosPicker(selection: $editor.pickedPhoto, matching: .images) {
            Image(systemName: "photo.badge.plus").font(.system(size: 18, weight: .medium)).frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Insert photo")
    }

    @ViewBuilder
    private func editActions(compact: Bool) -> some View {
        if compact {
            Menu {
                Button("Undo", systemImage: "arrow.uturn.backward") { notebook.undo() }
                    .disabled(!notebook.canUndo)
                Button("Redo", systemImage: "arrow.uturn.forward") { notebook.redo() }
                    .disabled(!notebook.canRedo)
                Button("Clear Page", systemImage: "trash", role: .destructive) { notebook.toggleStrip(.clearPage) }
                    .disabled(!page.canClear)
                Divider()
                Button("Style", systemImage: "paintpalette") { notebook.toggleStrip(.style) }
                Button("Export", systemImage: "arrow.up.doc") { notebook.toggleStrip(.export) }
                    .disabled(!notebook.canExportCurrentPage)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 18, weight: .medium))
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("More page actions")
        } else {
            toolButton("Undo", symbol: "arrow.uturn.backward", selected: false) { notebook.undo() }
                .disabled(!notebook.canUndo)
            toolButton("Redo", symbol: "arrow.uturn.forward", selected: false) { notebook.redo() }
                .disabled(!notebook.canRedo)
            toolButton("Clear Page", symbol: "trash", selected: notebook.openStrip == .clearPage) { notebook.toggleStrip(.clearPage) }
                .disabled(!page.canClear)
        }
    }

    /// Makes the files, then offers them in the share sheet. The strip stays open behind
    /// the sheet and closes once the files have gone somewhere; after Cancel it stays, so
    /// another choice is one tap away.
    private func export(_ format: Export.Format, wholeNotebook: Bool) {
        guard let anchor = editor.exportAnchor, exportTask == nil else { return }
        exportStatus = "Preparing export…"
        exportTask = Task {
            defer { exportTask = nil }
            do {
                try await ShareSheet.present(notebook, format: format, wholeNotebook: wholeNotebook,
                                             from: anchor, progress: { index, count in
                    exportStatus = "Preparing page \(index) of \(count)"
                }) { [notebook] result in
                    switch result {
                    case .success(true): if notebook.openStrip == .export { notebook.openStrip = nil }
                    case .success(false): break
                    case .failure(let error): notebook.errorMessage = "The export could not be completed. \(error.localizedDescription)"
                    }
                }
            } catch is CancellationError {
                // Leave the strip open to retry with another scope.
            } catch { notebook.errorMessage = error.localizedDescription }
        }
    }

    private func widthButton(index: Int) -> some View {
        Button { notebook.toggleStrip(.widths) } label: {
            Capsule()
                .fill(Color.primary)
                .frame(width: 24, height: [2.5, 5, 8][index])
                .frame(width: 44, height: 44)
                .opacity(notebook.settings.isWidthAvailable ? 1 : 0.58)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!notebook.settings.isWidthAvailable)
        .overlay { if !notebook.settings.isWidthAvailable { UnavailableSlash().allowsHitTesting(false) } }
        .accessibilityLabel("Stroke width, \(widthNames[index]), width options")
        .accessibilityValue(notebook.settings.isWidthAvailable ? "Available" : "Unavailable")
    }

    @ViewBuilder
    private func optionStrip(_ strip: NotebookModel.OptionStrip) -> some View {
        Group {
            switch strip {
            case .tools:
                HStack(spacing: 4) {
                    ForEach(WritingTool.pens) { tool in
                        Button {
                            notebook.selectWritingTool(tool)
                        } label: {
                            VStack(spacing: 3) {
                                writingIcon(tool).frame(height: 23)
                                Text(tool.name).font(.system(size: 11, weight: .medium)).lineLimit(1)
                            }
                            .frame(width: 84, height: 55)
                            .background(notebook.penTool == tool ? Color.blue.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 11))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(tool.name)
                        .accessibilityAddTraits(notebook.penTool == tool ? .isSelected : [])
                    }
                }
            case .colors:
                HStack(spacing: 4) {
                    ForEach(notebook.writingTool.colors) { color in
                        Button { notebook.selectColor(color) } label: {
                            ColorSwatch(color: Color(uiColor: color.uiColor(for: notebook.writingTool)), size: 24)
                                .frame(width: 52, height: 52)
                                .overlay {
                                    Circle()
                                        .strokeBorder(notebook.writingSelection.color == color ? Color.primary : .clear, lineWidth: 2)
                                        .frame(width: 34, height: 34)
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(color.name) ink")
                        .accessibilityAddTraits(notebook.writingSelection.color == color ? .isSelected : [])
                    }
                }
            case .widths:
                HStack(spacing: 4) {
                    ForEach(0..<3) { index in
                        Button { notebook.selectWidth(index) } label: {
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
                        Button { notebook.selectEraserKind(kind) } label: {
                            VStack(spacing: 3) {
                                Image(systemName: kind == .deleteLine ? "eraser.line.dashed" : "eraser")
                                    .font(.system(size: 19, weight: .medium))
                                    .frame(height: 23)
                                Text(kind.name).font(.system(size: 11, weight: .medium))
                            }
                            .frame(width: 84, height: 55)
                            .background(notebook.settings.eraserKind == kind ? Color.blue.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 11))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(notebook.settings.eraserKind == kind ? .isSelected : [])
                    }
                    Toggle("Auto-deselect", isOn: Binding(
                        get: { notebook.returnToWritingAfterErase },
                        set: { notebook.setReturnToWritingAfterErase($0) }
                    ))
                    .font(.system(size: 12))
                    .toggleStyle(CheckmarkToggleStyle())
                    .padding(.horizontal, 8)
                    .accessibilityLabel("Return to \(notebook.writingTool.name) after one eraser stroke")
                }
            case .export:
                VStack(spacing: 5) {
                    HStack(spacing: 10) {
                        SlidingSwitch(selection: $exportFormat, options: [.png, .pdf]) { format in
                            FileBadge(text: format == .pdf ? "PDF" : "PNG",
                                      tint: format == .pdf ? Color(red: 0.84, green: 0.20, blue: 0.17) : Color(red: 0.16, green: 0.47, blue: 0.85))
                                .frame(width: 44)
                        } accessibilityLabel: { $0 == .pdf ? "PDF" : "PNG" }
                        SlidingSwitch(selection: $exportWholeNotebook, options: [false, true],
                                      isEnabled: { $0 ? notebook.canExport : notebook.canExportCurrentPage }) { whole in
                            Text(whole ? "Whole Notebook" : "This Page")
                                .font(.system(size: 13, weight: .medium))
                        } accessibilityLabel: { $0 ? "Whole Notebook" : "This Page" }
                        Button("Export") { export(exportFormat, wholeNotebook: exportWholeNotebook) }
                            .font(.system(size: 14, weight: .semibold))
                            .buttonStyle(.borderedProminent)
                            .disabled(!(exportWholeNotebook ? notebook.canExport : notebook.canExportCurrentPage))
                            .accessibilityIdentifier("exportConfirm")
                            .background { ShareSheetAnchor { [editor] in editor.exportAnchor = $0 } }
                            .padding(.trailing, 2)
                    }
                    if exportFormat == .png {
                        Text("Look under View More for Save to Files.").font(.footnote).foregroundStyle(.secondary)
                    }
                }
            case .style:
                ViewThatFits(in: .vertical) {
                    styleStrip.fixedSize(horizontal: false, vertical: true)
                    ScrollView { styleStrip }
                }
                .frame(maxWidth: 560)
            case .clearPage:
                VStack(spacing: 8) {
                    Text("Remove all ink and photos? You can undo this action.")
                        .font(.system(size: 13))
                        .multilineTextAlignment(.center)
                    HStack(spacing: 8) {
                        Button("Cancel") { notebook.openStrip = nil }
                            .buttonStyle(.bordered)
                        Button("Clear Page", role: .destructive) {
                            notebook.clearPage()
                            editor.awaitingPastePoint = false
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .disabled(!page.canClear)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
            }
        }
        .padding(7)
        .panelBackground(RoundedRectangle(cornerRadius: 16), id: "strip", in: glassNamespace)
    }

    /// Paper and orientation for this page and pages added later, and the cover.
    private var styleStrip: some View {
        let canTurn = notebook.canChangeCurrentPageOrientation
        return VStack(alignment: .leading, spacing: 8) {
            Text("This page").font(.headline)
            Text(canTurn ? "Paper and orientation also set the defaults for new pages." :
                 "This page contains ink or photos. Only new pages can change orientation.")
                .font(.footnote)
            styleRow("Paper") {
                ForEach(PaperStyle.allCases, id: \.self) { paper in
                    styleChoice(page.paper == paper, title: paper.title, label: "\(paper.title) paper") {
                        notebook.selectPaper(paper)
                    } preview: {
                        PaperPreview(paper: paper, orientation: page.style.orientation).frame(width: 40, height: 40)
                    }
                }
            }
            styleRow(canTurn ? "Orientation" : "New pages") {
                ForEach([PageOrientation.portrait, .landscape], id: \.self) { orientation in
                    styleChoice((canTurn ? page.style.orientation : notebook.newPageStyle.orientation) == orientation, title: orientation.title, label: orientation.title) {
                        notebook.selectOrientation(orientation)
                    } preview: {
                        PaperPreview(paper: canTurn ? page.paper : notebook.newPageStyle.paper, orientation: orientation).frame(width: 40, height: 40)
                    }
                }
            }
            Text("New pages · \(notebook.newPageStyle.paper.title) · \(notebook.newPageStyle.orientation.title)")
                .font(.subheadline)
            if page.style != notebook.newPageStyle {
                Button("Use this page’s style for new pages") { notebook.useCurrentStyleForNewPages() }
                    .font(.subheadline).buttonStyle(.bordered)
            }
            Divider()
            Button {
                draftTitle = notebook.name
                editingTitle = true
            } label: {
                Label(notebook.name.isEmpty ? "Name this notebook" : notebook.name, systemImage: "pencil")
                    .lineLimit(1)
            }
            .accessibilityLabel("Rename notebook")
            styleRow("Cover") {
                styleChoice(notebook.cover == nil, title: "None", label: "No cover") {
                    notebook.selectCover(nil)
                } preview: {
                    PaperPreview(paper: .blank, orientation: .portrait)
                        .overlay { Image(systemName: "square.and.pencil").font(.system(size: 12)).foregroundStyle(.secondary) }
                        .frame(width: 40, height: 40)
                }
                ForEach(CoverColor.allCases, id: \.self) { color in
                    styleChoice(notebook.cover == color, title: color.title, label: "\(color.title) cover") {
                        notebook.selectCover(color)
                    } preview: {
                        NotebookCoverView(color: color, title: nil).frame(width: 30, height: 40)
                    }
                }
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
    }

    private func styleRow<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline.weight(.semibold))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 5)], alignment: .leading, spacing: 6) {
                content()
            }
        }
    }

    private func styleChoice<Preview: View>(_ selected: Bool, title: String, label: String, action: @escaping () -> Void,
                                            @ViewBuilder preview: () -> Preview) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                preview()
                Text(title).font(.caption.weight(selected ? .semibold : .medium)).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, minHeight: 64)
            .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2) }
            .background(selected ? Color.blue.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 11))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private var selectionBar: some View {
        HStack(spacing: 8) {
            if page.selection != nil {
                selectionAction("Cut", "scissors") { page.cutSelection() }
                selectionAction("Copy", "doc.on.doc") { page.copySelection() }
                selectionAction("Duplicate", "plus.square.on.square") { page.duplicateSelection() }
                selectionAction("Delete", "trash") { page.deleteSelection() }
                selectionAction("Deselect", "xmark.circle") { page.clearSelection() }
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
        notebook.mode == .eraser ? notebook.settings.eraserWidthIndex : notebook.writingSelection.widthIndex
    }

    private var widthNames: [String] {
        notebook.mode == .eraser ? ["Small", "Medium", "Large"] : ["Fine", "Regular", "Bold"]
    }

    private var colorAvailable: Bool { notebook.settings.isColorAvailable(notebook.writingSelection.color) }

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

    private func writingToolButton(_ tool: WritingTool, label: String, action: @escaping () -> Void) -> some View {
        let selected = notebook.mode == .writing(tool)
        return Button(action: action) {
            writingIcon(tool)
                .frame(width: 44, height: 44)
                .foregroundStyle(selected ? .white : .primary)
                .background(selected ? Color(red: 0.13, green: 0.20, blue: 0.30) : .clear, in: RoundedRectangle(cornerRadius: 12))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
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

/// A row of choices with a highlight that slides to the selected one.
private struct SlidingSwitch<Value: Hashable, Content: View>: View {
    @Binding var selection: Value
    let options: [Value]
    var isEnabled: (Value) -> Bool = { _ in true }
    @ViewBuilder let content: (Value) -> Content
    let accessibilityLabel: (Value) -> String
    @Namespace private var thumb

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                Button {
                    withAnimation(.smooth(duration: 0.25)) { selection = option }
                } label: {
                    content(option)
                        .padding(.horizontal, 12)
                        .frame(height: 44)
                        .background {
                            if selection == option {
                                RoundedRectangle(cornerRadius: 9)
                                    .fill(Color.blue.opacity(0.14))
                                    .matchedGeometryEffect(id: "thumb", in: thumb)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!isEnabled(option))
                .accessibilityLabel(accessibilityLabel(option))
                .accessibilityAddTraits(selection == option ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }
}

/// A small page with a folded corner and a coloured file-type label, like a file icon.
private struct FileBadge: View {
    let text: String
    let tint: Color

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            FoldedPage()
                .fill(Color.white)
                .overlay(FoldedPage().stroke(Color.primary, style: StrokeStyle(lineWidth: 1.3, lineJoin: .round)))
                .frame(width: 21, height: 27)
                .padding(.leading, 5)
            Text(text)
                .font(.system(size: 7.5, weight: .heavy))
                .foregroundStyle(.white)
                .padding(.horizontal, 2.5)
                .padding(.vertical, 1.5)
                .background(tint, in: RoundedRectangle(cornerRadius: 2.5))
                .padding(.bottom, 4)
        }
        .frame(width: 26, height: 27)
        .accessibilityHidden(true)
    }
}

/// A page outline with its top right corner folded over.
private struct FoldedPage: Shape {
    func path(in rect: CGRect) -> Path {
        let fold = rect.width * 0.34
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - fold, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + fold))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        path.move(to: CGPoint(x: rect.maxX - fold, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - fold, y: rect.minY + fold))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + fold))
        return path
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

extension View {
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

/// The page strip, wired to the notebook. Editing callbacks always act on the current page.
private struct PageStrip: UIViewRepresentable {
    let notebook: NotebookModel
    let page: PageModel
    let awaitingPastePoint: Bool
    let onTap: (CGPoint) -> Void

    func makeUIView(context: Context) -> PageStripView {
        let strip = PageStripView(pencilDelegate: notebook)
        strip.onCurrentPageChange = { [weak notebook] in notebook?.showPage($0) }
        strip.onAddPage = { [weak notebook] in notebook?.addPage() }
        strip.onInsertPageAtStart = { [weak notebook] in notebook?.insertNewPage(at: 0) }
        strip.onNavigationBegan = { [weak notebook] in notebook?.didBeginNavigating() }
        let overlay = strip.overlay
        overlay.onLasso = { [weak notebook] in notebook?.currentPage.select(in: $0) }
        overlay.onErase = { [weak notebook] in if let notebook { notebook.eraseLines(along: $0, on: notebook.currentPage) } }
        overlay.onClassicErase = { [weak notebook] in if let notebook { notebook.eraseClassic(along: $0, on: notebook.currentPage) } }
        overlay.onMove = { [weak notebook] in notebook?.currentPage.moveSelection(by: $0) }
        overlay.onResize = { [weak notebook] in notebook?.currentPage.resizeSelection(to: $0) }
        overlay.onPencilInteractionBegin = { [weak notebook] in notebook?.openStrip = nil }
        overlay.makeSelectionPreview = { [weak notebook] in
            guard let page = notebook?.currentPage, let selection = page.selection else { return nil }
            return Self.selectionPreview(page: page, selection: selection)
        }
        return strip
    }

    private static func selectionPreview(page: PageModel, selection: PageSelection) -> UIImage? {
        let bounds = selection.bounds.standardized
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let scale = min(1, 1024 / max(bounds.width, bounds.height))
        let size = CGSize(width: max(1, bounds.width * scale), height: max(1, bounds.height * scale))
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { _ in
            for photo in page.photos where selection.photoIDs.contains(photo.id) {
                let frame = CGRect(x: (photo.frame.minX - bounds.minX) * scale,
                                   y: (photo.frame.minY - bounds.minY) * scale,
                                   width: photo.frame.width * scale, height: photo.frame.height * scale)
                photo.image.draw(in: frame)
            }
            let strokes = page.canvas.drawing.strokes
            let chosen = selection.strokeIndices.compactMap { strokes.indices.contains($0) ? strokes[$0] : nil }
            if !chosen.isEmpty {
                let ink = PKDrawing(strokes: chosen).lightImage(from: bounds, scale: scale)
                ink.draw(in: CGRect(origin: .zero, size: size))
            }
        }
    }

    func updateUIView(_ strip: PageStripView, context: Context) {
        strip.update(pages: notebook.pages, current: notebook.currentPageIndex)
        let overlay = strip.overlay
        overlay.onTap = onTap
        overlay.selectionBounds = page.selection?.bounds
        overlay.lineWidth = notebook.settings.eraserWidth
        overlay.awaitingPastePoint = awaitingPastePoint
        if page.hasUnreadableDrawing { overlay.mode = .none }
        else if notebook.mode == .lasso { overlay.mode = .lasso }
        else if notebook.mode == .eraser && notebook.settings.eraserKind == .deleteLine { overlay.mode = .deleteLine }
        else if notebook.mode == .eraser && notebook.usesCustomClassicEraser { overlay.mode = .classic }
        else { overlay.mode = .none }
    }
}

@MainActor private final class EditorState: ObservableObject {
    @Published var pickedPhoto: PhotosPickerItem?
    @Published var awaitingPastePoint = false
    @Published var showsSidebar = false
    /// The Export button's anchor view, for the share sheet to point at.
    weak var exportAnchor: UIView?
}
