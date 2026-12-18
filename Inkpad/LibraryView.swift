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
                BannerView(banner: banner) {
                    if library.banner?.id == banner.id { library.undo() }
                }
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
                    Text("Create a notebook, or jot something down in a quick note.")
                } actions: {
                    HStack {
                        Button("Quick Note") { library.createQuickNote(in: folderID) }
                            .buttonStyle(.bordered)
                        Button("New Notebook") { showsNewNotebook = true }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
        }
        .navigationTitle(folderID.flatMap { library.folder($0)?.name } ?? "Notebooks")
        .toolbar {
            if library.manifest != nil {
                ToolbarItemGroup(placement: .primaryAction) {
                    UndoRedoButtons(library: library)
                    Button("New Folder", systemImage: "folder.badge.plus") { showsNewFolder = true }
                    Button("Quick Note", systemImage: "square.and.pencil") { library.createQuickNote(in: folderID) }
                    Button("New Notebook", systemImage: "plus") { showsNewNotebook = true }
                }
            }
        }
        .sheet(isPresented: $showsNewNotebook) {
            NewNotebookSheet(name: library.newNotebookName(in: folderID),
                             isTaken: { library.isNameTaken($0, kind: .notebook, in: folderID) }) { name, cover, style in
                library.createNotebook(name: name, cover: cover, style: style, in: folderID)
            }
        }
        .sheet(isPresented: $showsNewFolder) {
            NewFolderSheet(name: library.newFolderName(in: folderID),
                           isTaken: { library.isNameTaken($0, kind: .folder, in: folderID) }) { name, color in
                library.createFolder(name: name, color: color, in: folderID)
            }
        }
        .sheet(item: $moving) { item in MoveSheet(library: library, item: item) }
        .alert(renaming.map { if case .folder = $0 { "Rename Folder" } else { "Rename Notebook" } } ?? "",
               isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
               presenting: renaming) { item in
            TextField(library.name(of: item), text: $nameText)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { library.rename(item, to: nameText) }
                .disabled(nameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || renameClash(item) != nil)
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
                                 detail: library.summaries[id].map { summary in
                                     if summary.name.isEmpty || Calendar.current.isDate(summary.modified, equalTo: summary.created, toGranularity: .minute) {
                                         return summary.pageCount == 1 ? "1 page" : "\(summary.pageCount) pages"
                                     }
                                     return summary.modified.formatted(date: .abbreviated, time: .shortened)
                                 })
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
                nameText = library.storedName(of: item)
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
            Text(title)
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
        .accessibilityLabel(title)
        .accessibilityValue(detail ?? "")
        .accessibilityAddTraits(.isButton)
    }

    private var title: String { summary?.displayName ?? "Unreadable Notebook" }

    private var aspect: CGFloat {
        guard summary?.cover == nil, let size = summary?.pageSize, size.height > 0 else { return PageSize.a4Portrait.width / PageSize.a4Portrait.height }
        return size.width / size.height
    }

    @ViewBuilder
    private var coverView: some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        Group {
            if let color = summary?.cover {
                NotebookCoverView(color: color, title: summary?.name.isEmpty == true ? "Quick Note" : title)
            } else if let cover {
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

/// Draft choices are remembered only after successful creation.
private struct NewNotebookSheet: View {
    @State var name: String
    let isTaken: (String) -> Bool
    let onCreate: (String, CoverColor, PageStyle) -> Void
    @State private var orientation = PageOrientation(rawValue: UserDefaults.standard.string(forKey: "NewNotebookOrientation") ?? "") ?? .portrait
    @State private var cover = CoverColor(rawValue: UserDefaults.standard.string(forKey: "NewNotebookCover") ?? "") ?? .navy
    @State private var paper = PaperStyle(rawValue: UserDefaults.standard.string(forKey: "NewNotebookPaper") ?? "") ?? .squared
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
                Section("A4 orientation") {
                    HStack {
                        ForEach([PageOrientation.portrait, .landscape], id: \.self) { value in
                            Button { orientation = value } label: {
                                Label(value.title, systemImage: value == .portrait ? "rectangle.portrait" : "rectangle")
                                    .frame(maxWidth: .infinity, minHeight: 36)
                            }
                            .buttonStyle(.bordered)
                            .tint(orientation == value ? Color.accentColor : .secondary)
                            .accessibilityAddTraits(orientation == value ? .isSelected : [])
                        }
                    }
                }
                Section("Cover") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 66), spacing: 8)], spacing: 12) {
                        ForEach(CoverColor.allCases, id: \.self) { color in
                            choice(cover == color, title: color.title, label: "\(color.title) cover") { cover = color } preview: {
                                NotebookCoverView(color: color, title: nil).frame(width: 48, height: 64)
                            }
                        }
                    }
                    .padding(.vertical, 6)
                }
                Section("Paper") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 98), spacing: 8)], spacing: 12) {
                        ForEach(PaperStyle.allCases, id: \.self) { style in
                            choice(paper == style, title: style.title, label: "\(style.title) paper") { paper = style } preview: {
                                PaperPreview(paper: style, orientation: orientation).frame(height: 58)
                            }
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
            .navigationTitle("New Notebook")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        dismiss()
                        onCreate(name, cover, PageStyle(paper: paper, orientation: orientation))
                    }
                    .disabled(isTaken(name))
                }
            }
        }
        .presentationDetents([.large])
    }

    private func choice<Preview: View>(_ selected: Bool, title: String, label: String, action: @escaping () -> Void,
                                       @ViewBuilder preview: () -> Preview) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                preview()
                    .padding(4)
                    .overlay {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 3)
                    }
                Text(title)
                    .font(.caption.weight(selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color.accentColor : .primary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: - Covers and paper

extension CoverColor {
    var title: String {
        switch self {
        case .charcoal: "Charcoal"
        case .navy: "Navy"
        case .forest: "Forest"
        case .burgundy: "Burgundy"
        case .ochre: "Ochre"
        case .sand: "Sand"
        }
    }

    var color: Color {
        switch self {
        case .charcoal: Color(red: 0.22, green: 0.23, blue: 0.26)
        case .navy: Color(red: 0.14, green: 0.23, blue: 0.42)
        case .forest: Color(red: 0.17, green: 0.37, blue: 0.28)
        case .burgundy: Color(red: 0.50, green: 0.16, blue: 0.21)
        case .ochre: Color(red: 0.80, green: 0.56, blue: 0.20)
        case .sand: Color(red: 0.80, green: 0.73, blue: 0.60)
        }
    }
}

extension PaperStyle {
    var title: String {
        switch self {
        case .squared: "Squared"
        case .lined: "Lined"
        case .dotted: "Dotted"
        case .blank: "Blank"
        }
    }
}

extension PageOrientation {
    var title: String { self == .portrait ? "Portrait" : "Landscape" }
}

/// A notebook's front cover: cloth in its colour, a darker spine and a paper label with the
/// title. Without a title (a colour choice), just the label.
struct NotebookCoverView: View {
    let color: CoverColor
    let title: String?

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let spine = width * 0.09
            ZStack(alignment: .topLeading) {
                color.color
                LinearGradient(colors: [.white.opacity(0.10), .clear, .black.opacity(0.10)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Rectangle()
                    .fill(.black.opacity(0.22))
                    .frame(width: spine)
                Rectangle()
                    .fill(.white.opacity(0.18))
                    .frame(width: max(1, width * 0.006))
                    .offset(x: spine)
                RoundedRectangle(cornerRadius: width * 0.03)
                    .fill(Color(red: 0.97, green: 0.95, blue: 0.89))
                    .overlay {
                        if let title {
                            Text(title)
                                .font(.system(size: max(8, width * 0.075), weight: .semibold, design: .serif))
                                .foregroundStyle(Color(red: 0.20, green: 0.20, blue: 0.22))
                                .multilineTextAlignment(.center)
                                .lineLimit(3)
                                .minimumScaleFactor(0.6)
                                .padding(.horizontal, width * 0.04)
                        }
                    }
                    .frame(width: (width - spine) * 0.66, height: geometry.size.height * 0.2)
                    .offset(x: spine + (width - spine) * 0.17, y: geometry.size.height * 0.16)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.black.opacity(0.12), lineWidth: 1) }
    }
}

/// A small page showing a paper's ruling, drawn coarser than the real page so it reads at
/// this size.
struct PaperPreview: View {
    let paper: PaperStyle
    let orientation: PageOrientation

    var body: some View {
        let page = PageSize.a4(orientation)
        // As if the page were a quarter as wide: four times the spacing, relative to the page.
        let drawn = CGSize(width: page.width / 4, height: page.height / 4)
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(uiColor: PageView.paper)))
            let scale = size.width / drawn.width
            let path = Path(PageView.paperPath(paper, size: drawn, dotRadius: 1 / scale))
                .applying(CGAffineTransform(scaleX: scale, y: scale))
            if paper == .dotted {
                context.fill(path, with: .color(Color(uiColor: PageView.dotColor)))
            } else {
                context.stroke(path, with: .color(Color(uiColor: PageView.gridColor.withAlphaComponent(0.55))), lineWidth: 0.75)
            }
        }
        .aspectRatio(page.width / page.height, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(.black.opacity(0.15), lineWidth: 1) }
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
