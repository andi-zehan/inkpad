import SwiftUI

/// The library: folders and notebooks in a Files-style grid. Tap a notebook to open it, a
/// folder to go in; long-press either to rename, recolour, move or delete it. Deleted items
/// go to Recently Deleted, at the end of the top level, for 30 days.
struct LibraryView: View {
    @ObservedObject var library: LibraryModel

    var body: some View {
        NavigationStack(path: $library.path) {
            FolderView(library: library, covers: library.covers, folderID: nil)
                .navigationDestination(for: UUID.self) { id in
                    if id == LibraryModel.recentlyDeletedID {
                        RecentlyDeletedView(library: library, covers: library.covers)
                    } else {
                        FolderView(library: library, covers: library.covers, folderID: id)
                    }
                }
        }
        .overlay(alignment: .bottom) {
            if let banner = library.banner {
                BannerView(banner: banner) { library.undo() }
                    .padding(.bottom, 24)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .task(id: banner.id) {
                        try? await Task.sleep(for: .seconds(4))
                        if library.banner?.id == banner.id { library.banner = nil }
                    }
            }
        }
        .animation(.easeInOut(duration: 0.2), value: library.banner)
        .alert("Inkpad", isPresented: Binding(
            get: { library.errorMessage != nil },
            set: { if !$0 { library.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { library.errorMessage = nil }
        } message: {
            Text(library.errorMessage ?? "")
        }
    }
}

/// What just happened, with a button to take it back.
private struct BannerView: View {
    let banner: LibraryBanner
    let onUndo: () -> Void

    var body: some View {
        HStack(spacing: 16) {
            Text(banner.text)
                .font(.subheadline)
                .lineLimit(2)
            Button("Undo", action: onUndo)
                .font(.subheadline.weight(.semibold))
                .accessibilityIdentifier("bannerUndo")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
        .padding(.horizontal, 16)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("banner")
    }
}

/// Undo and Redo for library changes, with ⌘Z and ⇧⌘Z.
private struct UndoRedoButtons: View {
    @ObservedObject var library: LibraryModel

    var body: some View {
        Button("Undo", systemImage: "arrow.uturn.backward") { library.undo() }
            .keyboardShortcut("z", modifiers: .command)
            .disabled(!library.canUndo)
        Button("Redo", systemImage: "arrow.uturn.forward") { library.redo() }
            .keyboardShortcut("z", modifiers: [.command, .shift])
            .disabled(!library.canRedo)
    }
}

private let tileColumns = [GridItem(.adaptive(minimum: 160, maximum: 220), spacing: 28, alignment: .top)]
private let coverHeight: CGFloat = 210

/// One folder's contents, or the top level for a nil `folderID`.
private struct FolderView: View {
    @ObservedObject var library: LibraryModel
    @ObservedObject var covers: LibraryCovers
    let folderID: UUID?

    @State private var showsNewNotebook = false
    @State private var showsNewFolder = false
    @State private var renaming: LibraryItem?
    @State private var nameText = ""
    @State private var moving: LibraryItem?
    /// A finished PDF waiting for the Save dialog.
    @State private var exportedPDF: PDFFile?

    var body: some View {
        let items = library.items(in: folderID)
        let showsRecentlyDeleted = folderID == nil && !library.deletedItems.isEmpty
        ScrollView {
            LazyVGrid(columns: tileColumns, spacing: 36) {
                ForEach(items) { item in tile(item) }
                if showsRecentlyDeleted {
                    NavigationLink(value: LibraryModel.recentlyDeletedID) {
                        FolderTile(name: "Recently Deleted", color: .recentlyDeleted, badge: "trash.fill",
                                   detail: itemCount(library.deletedItems.count))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("recentlyDeleted")
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 20)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .overlay {
            if library.manifest == nil {
                ContentUnavailableView("Library Unavailable", systemImage: "exclamationmark.triangle",
                                       description: Text("Your notebooks could not be read. Inkpad will not change them."))
            } else if items.isEmpty && !showsRecentlyDeleted {
                ContentUnavailableView {
                    Label(folderID == nil ? "No Notebooks" : "Empty Folder", systemImage: "book.closed")
                } description: {
                    Text("Create a notebook to start writing.")
                } actions: {
                    Button("New Notebook") { showsNewNotebook = true }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .navigationTitle(folderID.flatMap { library.folder($0)?.name } ?? "Notebooks")
        .toolbar {
            if library.manifest != nil {
                ToolbarItemGroup(placement: .primaryAction) {
                    UndoRedoButtons(library: library)
                    Button("New Folder", systemImage: "folder.badge.plus") { showsNewFolder = true }
                    Button("New Notebook", systemImage: "plus") { showsNewNotebook = true }
                }
            }
        }
        .sheet(isPresented: $showsNewNotebook) {
            NewNotebookSheet(name: library.newNotebookName(in: folderID),
                             isTaken: { library.isNameTaken($0, kind: .notebook, in: folderID) }) { name, orientation in
                library.createNotebook(name: name, orientation: orientation, in: folderID)
            }
        }
        .sheet(isPresented: $showsNewFolder) {
            NewFolderSheet(name: library.newFolderName(in: folderID),
                           isTaken: { library.isNameTaken($0, kind: .folder, in: folderID) }) { name, color in
                library.createFolder(name: name, color: color, in: folderID)
            }
        }
        .sheet(item: $moving) { item in MoveSheet(library: library, item: item) }
        .fileExporter(isPresented: Binding(get: { exportedPDF != nil }, set: { if !$0 { exportedPDF = nil } }),
                      document: exportedPDF, contentType: .pdf, defaultFilename: exportedPDF?.name) { result in
            if case .failure(let error) = result { library.errorMessage = "The PDF could not be saved. \(error.localizedDescription)" }
        }
        .alert(renaming.map { if case .folder = $0 { "Rename Folder" } else { "Rename Notebook" } } ?? "",
               isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
               presenting: renaming) { item in
            TextField("Name", text: $nameText)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { library.rename(item, to: nameText) }
                .disabled(renameClash(item) != nil)
        } message: { item in
            if let clash = renameClash(item) { Text(clash) }
        }
    }

    /// Why the typed name can't be used, or nil if it can.
    private func renameClash(_ item: LibraryItem) -> String? {
        guard library.isNameTaken(nameText, kind: item.kind, in: folderID, excluding: item.id) else { return nil }
        return "There is already \(item.kind.article) with this name here."
    }

    private func tile(_ item: LibraryItem) -> some View {
        Group {
            switch item {
            case .notebook(let id):
                Button { library.open(id) } label: {
                    NotebookTile(summary: library.summaries[id], cover: covers.image(for: id),
                                 detail: library.summaries[id].map { $0.modified.formatted(date: .abbreviated, time: .shortened) })
                }
                .onAppear { library.loadCover(id) }
                .accessibilityIdentifier("notebook")
            case .folder(let folder):
                NavigationLink(value: folder.id) {
                    FolderTile(name: folder.name, color: folder.color.color, detail: itemCount(folder.items.count))
                }
                .accessibilityIdentifier("folder")
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Rename", systemImage: "pencil") {
                nameText = library.name(of: item)
                renaming = item
            }
            .disabled(item.isUnreadableNotebook(in: library))
            if case .folder(let folder) = item {
                Picker(selection: Binding(get: { folder.color }, set: { library.recolor(folder, to: $0) })) {
                    ForEach(FolderColor.allCases, id: \.self) { color in
                        Label(color.title, systemImage: "circle.fill").tag(color)
                    }
                } label: {
                    Label("Color", systemImage: "paintpalette")
                }
                .pickerStyle(.menu)
            }
            Button("Move", systemImage: "folder") { moving = item }
            if case .notebook(let id) = item, let name = library.summaries[id]?.name {
                Button("Export PDF", systemImage: "arrow.up.doc") {
                    do { exportedPDF = try library.exportPDF(id) }
                    catch { library.errorMessage = "“\(name)” could not be exported. \(error.localizedDescription)" }
                }
            }
            Divider()
            Button("Delete", systemImage: "trash", role: .destructive) { library.delete(item) }
        }
    }
}

private func itemCount(_ count: Int) -> String { count == 1 ? "1 item" : "\(count) items" }

private func daysLeft(_ entry: DeletedItem) -> String {
    let days = entry.daysLeft()
    return days == 1 ? "1 day" : "\(days) days"
}

/// What was deleted in the last 30 days. Items can be recovered or deleted for good, but not
/// opened.
private struct RecentlyDeletedView: View {
    @ObservedObject var library: LibraryModel
    @ObservedObject var covers: LibraryCovers

    @State private var choosing: DeletedItem?
    @State private var deletingNow: DeletedItem?
    @State private var confirmsEmpty = false

    var body: some View {
        let entries = library.deletedItems
        ScrollView {
            LazyVGrid(columns: tileColumns, spacing: 36) {
                ForEach(entries, id: \.item.id) { entry in tile(entry) }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 20)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .overlay {
            if entries.isEmpty {
                ContentUnavailableView("No Recently Deleted Items", systemImage: "trash",
                                       description: Text("Deleted notebooks and folders stay here for 30 days."))
            }
        }
        .navigationTitle("Recently Deleted")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                UndoRedoButtons(library: library)
                Button("Empty", role: .destructive) { confirmsEmpty = true }
                    .disabled(entries.isEmpty)
            }
        }
        .confirmationDialog(choosing.map { "“\(library.name(of: $0.item))” is in Recently Deleted." } ?? "",
                            isPresented: Binding(get: { choosing != nil }, set: { if !$0 { choosing = nil } }),
                            titleVisibility: .visible, presenting: choosing) { entry in
            Button("Recover") { library.recover(entry.item.id) }
            Button("Delete Now", role: .destructive) { deletingNow = entry }
        }
        .alert(deletingNow.map { "Delete “\(library.name(of: $0.item))” Now?" } ?? "",
               isPresented: Binding(get: { deletingNow != nil }, set: { if !$0 { deletingNow = nil } }),
               presenting: deletingNow) { entry in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { library.deleteNow(entry.item.id) }
        } message: { entry in
            Text(deleteNowMessage(entry.item))
        }
        .alert("Empty Recently Deleted?", isPresented: $confirmsEmpty) {
            Button("Cancel", role: .cancel) {}
            Button("Empty", role: .destructive) { library.emptyRecentlyDeleted() }
        } message: {
            Text("Everything in Recently Deleted will be deleted. This can’t be undone.")
        }
    }

    private func deleteNowMessage(_ item: LibraryItem) -> String {
        switch item {
        case .notebook:
            return "The notebook and all its pages will be deleted. This can’t be undone."
        case .folder:
            let count = item.notebookIDs.count
            let contents = count == 0 ? "" : count == 1 ? " and the notebook in it" : " and the \(count) notebooks in it"
            return "The folder\(contents) will be deleted. This can’t be undone."
        }
    }

    private func tile(_ entry: DeletedItem) -> some View {
        Button { choosing = entry } label: {
            switch entry.item {
            case .notebook(let id):
                NotebookTile(summary: library.summaries[id], cover: covers.image(for: id), detail: daysLeft(entry))
                    .onAppear { library.loadCover(id) }
            case .folder(let folder):
                FolderTile(name: folder.name, color: folder.color.color, detail: daysLeft(entry))
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("deletedItem")
        .contextMenu {
            Button("Recover", systemImage: "arrow.uturn.backward") { library.recover(entry.item.id) }
            Divider()
            Button("Delete Now", systemImage: "trash", role: .destructive) { deletingNow = entry }
        }
    }
}

private extension LibraryItem {
    @MainActor func isUnreadableNotebook(in library: LibraryModel) -> Bool {
        if case .notebook(let id) = self { library.summaries[id] == nil } else { false }
    }
}

extension FolderColor {
    var color: Color {
        switch self {
        case .blue: Color(red: 0.36, green: 0.62, blue: 0.90)
        case .green: Color(red: 0.36, green: 0.72, blue: 0.45)
        case .yellow: Color(red: 0.96, green: 0.76, blue: 0.22)
        case .orange: Color(red: 0.96, green: 0.55, blue: 0.24)
        case .purple: Color(red: 0.63, green: 0.47, blue: 0.86)
        }
    }

    var title: String { rawValue.capitalized }
}

private extension Color {
    /// Recently Deleted's own grey, unlike any folder colour.
    static let recentlyDeleted = Color(white: 0.58)
}

private struct NotebookTile: View {
    let summary: NotebookSummary?
    let cover: UIImage?
    /// The line under the name: when it changed, or how long it stays in Recently Deleted.
    let detail: String?

    var body: some View {
        VStack(spacing: 6) {
            coverView
                .frame(maxWidth: .infinity, minHeight: coverHeight, maxHeight: coverHeight, alignment: .bottom)
                .padding(.bottom, 4)
            Text(summary?.name ?? "Unreadable Notebook")
                .font(.subheadline.weight(.medium))
                .lineLimit(2)
                .multilineTextAlignment(.center)
            if let detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(summary?.name ?? "Unreadable Notebook")
        .accessibilityValue(detail ?? "")
        .accessibilityAddTraits(.isButton)
    }

    private var aspect: CGFloat {
        guard let size = summary?.pageSize, size.height > 0 else { return PageSize.a4Portrait.width / PageSize.a4Portrait.height }
        return size.width / size.height
    }

    @ViewBuilder
    private var coverView: some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        Group {
            if let cover {
                Image(uiImage: cover).resizable().interpolation(.high)
            } else {
                Color(uiColor: PageView.paper)
                    .overlay {
                        if summary == nil {
                            Image(systemName: "exclamationmark.triangle").font(.title).foregroundStyle(.secondary)
                        }
                    }
            }
        }
        .aspectRatio(aspect, contentMode: .fit)
        .clipShape(shape)
        .overlay { shape.strokeBorder(.black.opacity(0.1), lineWidth: 1) }
        .shadow(color: .black.opacity(0.12), radius: 5, y: 2)
    }
}

private struct FolderTile: View {
    let name: String
    let color: Color
    /// A symbol drawn on the folder, for Recently Deleted.
    var badge: String?
    let detail: String

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "folder.fill")
                .font(.system(size: 120))
                .foregroundStyle(color)
                .overlay {
                    if let badge {
                        Image(systemName: badge)
                            .font(.system(size: 40))
                            .foregroundStyle(.white)
                            .offset(y: 8)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: coverHeight, maxHeight: coverHeight, alignment: .bottom)
                .padding(.bottom, 4)
            Text(name)
                .font(.subheadline.weight(.medium))
                .lineLimit(2)
                .multilineTextAlignment(.center)
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(detail)
        .accessibilityAddTraits(.isButton)
    }
}

/// Name and colour for a new folder.
private struct NewFolderSheet: View {
    @State var name: String
    let isTaken: (String) -> Bool
    let onCreate: (String, FolderColor) -> Void
    @State private var color: FolderColor = .blue
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                        .accessibilityIdentifier("folderName")
                } header: {
                    Text("Name")
                } footer: {
                    if isTaken(name) {
                        Text("There is already a folder with this name here.")
                            .foregroundStyle(.red)
                    }
                }
                Section("Color") {
                    HStack(spacing: 20) {
                        ForEach(FolderColor.allCases, id: \.self) { option in swatch(option) }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
            }
            .navigationTitle("New Folder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        dismiss()
                        onCreate(name, color)
                    }
                    .disabled(isTaken(name))
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func swatch(_ option: FolderColor) -> some View {
        let selected = color == option
        return Button { color = option } label: {
            Image(systemName: "folder.fill")
                .font(.system(size: 40))
                .foregroundStyle(option.color)
                .padding(8)
                .overlay {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 3)
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(option.title)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Name and page orientation for a new notebook. The orientation is fixed after this.
private struct NewNotebookSheet: View {
    @State var name: String
    let isTaken: (String) -> Bool
    let onCreate: (String, PageOrientation) -> Void
    @AppStorage("NewNotebookOrientation") private var orientation: PageOrientation = .portrait
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                        .accessibilityIdentifier("notebookName")
                } header: {
                    Text("Name")
                } footer: {
                    if isTaken(name) {
                        Text("There is already a notebook with this name here.")
                            .foregroundStyle(.red)
                    }
                }
                Section {
                    HStack(spacing: 16) {
                        option(.portrait, "Portrait")
                        option(.landscape, "Landscape")
                    }
                    .padding(.vertical, 8)
                } header: {
                    Text("Pages")
                } footer: {
                    Text("A4. The orientation can’t be changed later.")
                }
            }
            .navigationTitle("New Notebook")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        dismiss()
                        onCreate(name, orientation)
                    }
                    .disabled(isTaken(name))
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func option(_ value: PageOrientation, _ title: String) -> some View {
        let selected = orientation == value
        let size = PageSize.a4(value)
        return Button { orientation = value } label: {
            VStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color(uiColor: PageView.paper))
                    .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(selected ? Color.accentColor : .secondary.opacity(0.4), lineWidth: selected ? 3 : 1) }
                    .aspectRatio(size.width / size.height, contentMode: .fit)
                    .frame(height: 90)
                Text(title)
                    .font(.subheadline.weight(selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color.accentColor : .primary)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Picks the folder to move a notebook or folder into.
private struct MoveSheet: View {
    @ObservedObject var library: LibraryModel
    let item: LibraryItem
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let current = library.parent(of: item.id)
        NavigationStack {
            List {
                row(nil, name: "Notebooks", symbol: "books.vertical", depth: 0, current: current)
                ForEach(library.allFolders, id: \.folder.id) { entry in
                    row(entry.folder.id, name: entry.folder.name, symbol: "folder", depth: entry.depth + 1, current: current)
                }
            }
            .navigationTitle("Move “\(library.name(of: item))”")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }

    private func row(_ folder: UUID?, name: String, symbol: String, depth: Int, current: UUID?) -> some View {
        let isCurrent = folder == current
        let clashes = !isCurrent && library.nameClashes(moving: item, to: folder)
        return Button {
            library.move(item, to: folder)
            dismiss()
        } label: {
            HStack {
                Label(name, systemImage: symbol)
                Spacer()
                if isCurrent { Text("Current").foregroundStyle(.secondary) }
                else if clashes { Text("Name in use").foregroundStyle(.secondary) }
            }
            .padding(.leading, CGFloat(depth) * 22)
        }
        .disabled(isCurrent || clashes || !library.canMove(item.id, to: folder))
    }
}
