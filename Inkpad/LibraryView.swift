import SwiftUI

/// The library: folders and notebooks in a Files-style grid. Tap a notebook to open it, a
/// folder to go in; long-press either to rename, move or delete it.
struct LibraryView: View {
    @ObservedObject var library: LibraryModel

    var body: some View {
        NavigationStack(path: $library.path) {
            FolderView(library: library, covers: library.covers, folderID: nil)
                .navigationDestination(for: UUID.self) { id in
                    FolderView(library: library, covers: library.covers, folderID: id)
                }
        }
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

/// One folder's contents, or the top level for a nil `folderID`.
private struct FolderView: View {
    @ObservedObject var library: LibraryModel
    @ObservedObject var covers: LibraryCovers
    let folderID: UUID?

    @State private var showsNewNotebook = false
    @State private var namePrompt: NamePrompt?
    @State private var nameText = ""
    @State private var moving: LibraryItem?
    @State private var deleting: LibraryItem?
    /// A finished PDF waiting for the Save dialog.
    @State private var exportedPDF: PDFFile?

    private enum NamePrompt {
        case newFolder
        case rename(LibraryItem)
    }

    private static let coverHeight: CGFloat = 210

    var body: some View {
        let items = library.items(in: folderID)
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 160, maximum: 220), spacing: 28, alignment: .top)],
                      spacing: 36) {
                ForEach(items) { item in tile(item) }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 20)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .overlay {
            if library.manifest == nil {
                ContentUnavailableView("Library Unavailable", systemImage: "exclamationmark.triangle",
                                       description: Text("Your notebooks could not be read. Inkpad will not change them."))
            } else if items.isEmpty {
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
                    Button("New Folder", systemImage: "folder.badge.plus") {
                        nameText = library.newFolderName(in: folderID)
                        namePrompt = .newFolder
                    }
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
        .sheet(item: $moving) { item in MoveSheet(library: library, item: item) }
        .fileExporter(isPresented: Binding(get: { exportedPDF != nil }, set: { if !$0 { exportedPDF = nil } }),
                      document: exportedPDF, contentType: .pdf, defaultFilename: exportedPDF?.name) { result in
            if case .failure(let error) = result { library.errorMessage = "The PDF could not be saved. \(error.localizedDescription)" }
        }
        .alert(namePromptTitle, isPresented: Binding(get: { namePrompt != nil }, set: { if !$0 { namePrompt = nil } })) {
            TextField("Name", text: $nameText)
            Button("Cancel", role: .cancel) {}
            Button(namePromptAction) {
                switch namePrompt {
                case .newFolder: library.createFolder(name: nameText, in: folderID)
                case .rename(let item): library.rename(item, to: nameText)
                case nil: break
                }
            }
            .disabled(namePromptClash != nil)
        } message: {
            if let clash = namePromptClash { Text(clash) }
        }
        .alert(deleting.map { "Delete “\(library.name(of: $0))”?" } ?? "",
               isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
               presenting: deleting) { item in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { library.delete(item) }
        } message: { item in
            Text(deleteMessage(item))
        }
    }

    private var namePromptTitle: String {
        switch namePrompt {
        case .newFolder: "New Folder"
        case .rename(let item): if case .folder = item { "Rename Folder" } else { "Rename Notebook" }
        case nil: ""
        }
    }

    /// Why the typed name can't be used, or nil if it can.
    private var namePromptClash: String? {
        let kind: LibraryItem.NameKind, excluding: UUID?
        switch namePrompt {
        case .newFolder: (kind, excluding) = (.folder, nil)
        case .rename(let item): (kind, excluding) = (item.kind, item.id)
        case nil: return nil
        }
        guard library.isNameTaken(nameText, kind: kind, in: folderID, excluding: excluding) else { return nil }
        return "There is already \(kind.article) with this name here."
    }

    private var namePromptAction: String {
        if case .newFolder = namePrompt { "Create" } else { "Rename" }
    }

    private func deleteMessage(_ item: LibraryItem) -> String {
        switch item {
        case .notebook:
            return "The notebook and all its pages will be deleted. This can’t be undone."
        case .folder:
            let count = item.notebookIDs.count
            let contents = count == 0 ? "" : count == 1 ? " and the notebook in it" : " and the \(count) notebooks in it"
            return "The folder\(contents) will be deleted. This can’t be undone."
        }
    }

    private func tile(_ item: LibraryItem) -> some View {
        Group {
            switch item {
            case .notebook(let id):
                Button { library.open(id) } label: {
                    NotebookTile(summary: library.summaries[id], cover: covers.image(for: id), coverHeight: Self.coverHeight)
                }
                .onAppear { library.loadCover(id) }
                .accessibilityIdentifier("notebook")
            case .folder(let folder):
                NavigationLink(value: folder.id) {
                    FolderTile(folder: folder, coverHeight: Self.coverHeight)
                }
                .accessibilityIdentifier("folder")
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Rename", systemImage: "pencil") {
                nameText = library.name(of: item)
                namePrompt = .rename(item)
            }
            .disabled(item.isUnreadableNotebook(in: library))
            Button("Move", systemImage: "folder") { moving = item }
            if case .notebook(let id) = item, let name = library.summaries[id]?.name {
                Button("Export PDF", systemImage: "arrow.up.doc") {
                    do { exportedPDF = try library.exportPDF(id) }
                    catch { library.errorMessage = "“\(name)” could not be exported. \(error.localizedDescription)" }
                }
            }
            Divider()
            Button("Delete", systemImage: "trash", role: .destructive) { deleting = item }
        }
    }
}

private extension LibraryItem {
    @MainActor func isUnreadableNotebook(in library: LibraryModel) -> Bool {
        if case .notebook(let id) = self { library.summaries[id] == nil } else { false }
    }
}

private struct NotebookTile: View {
    let summary: NotebookSummary?
    let cover: UIImage?
    let coverHeight: CGFloat

    var body: some View {
        VStack(spacing: 6) {
            coverView
                .frame(maxWidth: .infinity, minHeight: coverHeight, maxHeight: coverHeight, alignment: .bottom)
                .padding(.bottom, 4)
            Text(summary?.name ?? "Unreadable Notebook")
                .font(.subheadline.weight(.medium))
                .lineLimit(2)
                .multilineTextAlignment(.center)
            if let summary {
                Text(summary.modified.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(summary?.name ?? "Unreadable Notebook")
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
    let folder: LibraryFolder
    let coverHeight: CGFloat

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "folder.fill")
                .font(.system(size: 120))
                .foregroundStyle(Color(red: 0.36, green: 0.62, blue: 0.90))
                .frame(maxWidth: .infinity, minHeight: coverHeight, maxHeight: coverHeight, alignment: .bottom)
                .padding(.bottom, 4)
            Text(folder.name)
                .font(.subheadline.weight(.medium))
                .lineLimit(2)
                .multilineTextAlignment(.center)
            Text(folder.items.count == 1 ? "1 item" : "\(folder.items.count) items")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(folder.name)
        .accessibilityValue(folder.items.count == 1 ? "1 item" : "\(folder.items.count) items")
        .accessibilityAddTraits(.isButton)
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
