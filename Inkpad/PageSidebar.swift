import SwiftUI

/// The page navigator: a thumbnail per page. Tap to go to a page, drag to reorder, and
/// long-press for New Page Before or After, Duplicate and Delete. Every action is undoable.
struct PageSidebar: View {
    @ObservedObject var notebook: NotebookModel
    @ObservedObject var thumbnails: PageThumbnails

    static let width: CGFloat = 184

    var body: some View {
        ScrollViewReader { proxy in
            List {
                ForEach(Array(notebook.pages.enumerated()), id: \.element.id) { index, page in
                    row(page, index: index)
                        .id(page.id)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 6, leading: 14, bottom: 6, trailing: 14))
                }
                .onMove { source, offset in
                    guard let from = source.first else { return }
                    notebook.movePage(from: from, to: offset > from ? offset - 1 : offset)
                }

                Button { notebook.addPage() } label: {
                    Label("Add Page", systemImage: "plus")
                        .font(.system(size: 14, weight: .medium))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .moveDisabled(true)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .onAppear { proxy.scrollTo(notebook.currentPage.id, anchor: .center) }
            .onChange(of: notebook.currentPageIndex) { _, _ in
                withAnimation { proxy.scrollTo(notebook.currentPage.id) }
            }
        }
        .frame(width: Self.width)
        .frame(maxHeight: .infinity)
        .panelBackground(RoundedRectangle(cornerRadius: 19, style: .continuous))
        .accessibilityIdentifier("pageSidebar")
    }

    private func row(_ page: PageModel, index: Int) -> some View {
        let isCurrent = index == notebook.currentPageIndex
        return Button { notebook.showPage(index) } label: {
            VStack(spacing: 5) {
                thumbnail(page)
                    .overlay {
                        RoundedRectangle(cornerRadius: 4)
                            .strokeBorder(isCurrent ? Color.accentColor : .black.opacity(0.12), lineWidth: isCurrent ? 3 : 1)
                    }
                    .shadow(color: .black.opacity(0.08), radius: 3, y: 1)
                Text("\(index + 1)")
                    .font(.system(size: 12, weight: isCurrent ? .semibold : .regular))
                    .foregroundStyle(isCurrent ? Color.accentColor : .secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onAppear { notebook.loadThumbnail(for: page) }
        // Lets a row be picked up, so the List reorders it (`onMove`) without edit mode.
        // Long-press still opens the menu; moving the finger turns it into a drag.
        .onDrag { NSItemProvider(object: page.id.uuidString as NSString) }
        .contextMenu {
            Button("New Page Before", systemImage: "doc.badge.plus") { notebook.insertNewPage(at: index) }
            Button("New Page After", systemImage: "doc.badge.plus") { notebook.insertNewPage(at: index + 1) }
            Button("Duplicate", systemImage: "plus.square.on.square") { notebook.duplicatePage(page) }
                .disabled(page.hasUnreadableDrawing)
            Divider()
            Button("Delete", systemImage: "trash", role: .destructive) { notebook.deletePage(page) }
                .disabled(!notebook.canDeletePages || page.hasUnreadableDrawing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Page \(index + 1)")
        .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("pageThumbnail")
    }

    @ViewBuilder
    private func thumbnail(_ page: PageModel) -> some View {
        let aspect = page.size.width / max(1, page.size.height)
        if let image = thumbnails.image(for: page.id) {
            Image(uiImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(aspect, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 4))
        } else {
            RoundedRectangle(cornerRadius: 4)
                .fill(Color(uiColor: PageView.paper))
                .aspectRatio(aspect, contentMode: .fit)
        }
    }
}
