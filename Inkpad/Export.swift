import PencilKit
import SwiftUI
import UniformTypeIdentifiers

/// Exports a page or a whole notebook as PDF or PNG.
///
/// PDF: one A4 page per notebook page, turned to match it, with paper and its ruling, photos,
/// then ink. The ruling is vector lines or dots; PencilKit can't export ink as vectors, so ink goes in as an image at
/// `inkPixelsPerPoint`, sharp in print but not selectable.
///
/// PNG: one image per notebook page, the page itself without the PDF's paper margin, at the
/// same pixel density as the PDF's ink.
enum Export {
    enum Format: String { case pdf, png }

    /// A4 in PDF points (210 × 297 mm).
    static let a4Portrait = CGSize(width: 595.28, height: 841.89)
    /// Ink image pixels per PDF point: 3 is 216 dpi.
    static let inkPixelsPerPoint: CGFloat = 3
    /// Grid line width in PDF points: a hairline, like on screen.
    static let gridLineWidth: CGFloat = 0.35

    enum ExportError: LocalizedError {
        case unreadablePage

        var errorDescription: String? {
            switch self {
            case .unreadablePage: "A page of this notebook could not be opened, so it can't be exported."
            }
        }
    }

    /// One page to export: its ink and photos, and its size and paper.
    struct PageContent {
        var drawing: PKDrawing
        var photos: [PagePhoto]
        var size: CGSize
        var paper: PaperStyle
    }

    /// The PDF page for a notebook page size: A4, turned to match the notebook.
    static func paperSize(for pageSize: CGSize) -> CGSize {
        pageSize.width > pageSize.height ? CGSize(width: a4Portrait.height, height: a4Portrait.width) : a4Portrait
    }

    /// Where page coordinates land on the PDF page: scaled to fit, centered. Inkpad's A4
    /// page is 1 : 1.4144 rather than 1 : √2, so a sliver of paper shows top and bottom.
    static func placement(of pageSize: CGSize, on paper: CGSize) -> (scale: CGFloat, origin: CGPoint) {
        let scale = min(paper.width / pageSize.width, paper.height / pageSize.height)
        return (scale, CGPoint(x: (paper.width - pageSize.width * scale) / 2,
                               y: (paper.height - pageSize.height * scale) / 2))
    }

    /// A file name for the notebook, without extension: its name without characters file
    /// systems refuse.
    static func fileName(for name: String) -> String {
        let cleaned = name.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.controlCharacters))
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        return cleaned.isEmpty ? "Notebook" : String(cleaned.prefix(120))
    }

    /// A file name for one page, without extension: "Notebook-007". The number has three
    /// digits, or more when the notebook has more than 999 pages, so files sort in order.
    static func fileName(for name: String, pageNumber: Int, pageCount: Int) -> String {
        let digits = max(3, String(pageCount).count)
        let number = String(pageNumber)
        return fileName(for: name) + "-" + String(repeating: "0", count: max(0, digits - number.count)) + number
    }

    /// Makes a PDF in memory. Pages are loaded one at a time through `page`, so a long
    /// notebook never has every page in memory.
    @MainActor
    static func pdf(title: String, fileName: String, pageCount: Int,
                    page: (Int) throws -> PageContent) throws -> ExportFile {
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [kCGPDFContextTitle as String: title, kCGPDFContextCreator as String: "Inkpad"]
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: a4Portrait), format: format)
        var failure: Error?
        let data = renderer.pdfData { context in
            for index in 0..<pageCount {
                do {
                    try autoreleasepool {
                        let content = try page(index)
                        // Pages can differ in orientation; each PDF page follows its own.
                        let paper = paperSize(for: content.size)
                        context.beginPage(withBounds: CGRect(origin: .zero, size: paper), pageInfo: [:])
                        let cg = context.cgContext
                        let (scale, origin) = placement(of: content.size, on: paper)
                        PageView.paper.setFill()
                        cg.fill(CGRect(origin: .zero, size: paper))
                        cg.translateBy(x: origin.x, y: origin.y)
                        cg.scaleBy(x: scale, y: scale)
                        draw(content, paperScale: scale, in: cg)
                    }
                } catch {
                    failure = error
                    return
                }
            }
        }
        if let failure { throw failure }
        return ExportFile(name: fileName, contentType: .pdf, data: data)
    }

    /// Makes a PNG of one page, at the pixel density the page's ink has in the PDF.
    @MainActor
    static func png(fileName: String, content: PageContent) -> ExportFile {
        let pageSize = content.size
        let paperScale = placement(of: pageSize, on: paperSize(for: pageSize)).scale
        let format = UIGraphicsImageRendererFormat()
        format.scale = paperScale * inkPixelsPerPoint
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: pageSize, format: format)
        let data = autoreleasepool {
            renderer.pngData { context in
                PageView.paper.setFill()
                context.fill(CGRect(origin: .zero, size: pageSize))
                draw(content, paperScale: paperScale, in: context.cgContext)
            }
        }
        return ExportFile(name: fileName, contentType: .png, data: data)
    }

    /// Draws a page in page coordinates: ruling, photos, then ink. `paperScale` is page points
    /// to PDF points, which sets the ruling's line width and the ink's resolution.
    @MainActor
    private static func draw(_ content: PageContent, paperScale: CGFloat, in cg: CGContext) {
        let pageSize = content.size
        let bounds = CGRect(origin: .zero, size: pageSize)
        cg.saveGState()
        defer { cg.restoreGState() }
        cg.clip(to: bounds)
        PageView.drawPaper(content.paper, in: cg, size: pageSize, lineWidth: gridLineWidth / paperScale)
        for photo in content.photos { photo.image.draw(in: photo.frame) }
        // Only the area with ink, so a nearly empty page doesn't carry a page-sized image.
        let inkBounds = content.drawing.bounds.intersection(bounds).integral
        if !content.drawing.strokes.isEmpty, !inkBounds.isNull, !inkBounds.isEmpty {
            content.drawing.lightImage(from: inkBounds, scale: paperScale * inkPixelsPerPoint).draw(in: inkBounds)
        }
    }
}

extension NotebookModel {
    /// The current page, or the whole notebook, as files to save: one PDF, or one PNG per
    /// page. From the pages in memory, so unsaved changes are included.
    func export(_ format: Export.Format, wholeNotebook: Bool) throws -> [ExportFile] {
        guard wholeNotebook ? canExport : canExportCurrentPage else { throw Export.ExportError.unreadablePage }
        let pages = pages
        let indices = wholeNotebook ? Array(pages.indices) : [currentPageIndex]
        let content = { (index: Int) throws -> Export.PageContent in
            let page = pages[index]
            guard let content = self.contentForPage(page) else { throw Export.ExportError.unreadablePage }
            return Export.PageContent(drawing: content.drawing, photos: content.photos, size: page.size, paper: page.paper)
        }
        let pageFileName = { (index: Int) in Export.fileName(for: self.displayName, pageNumber: index + 1, pageCount: pages.count) }
        switch format {
        case .pdf:
            let fileName = wholeNotebook ? Export.fileName(for: displayName) : pageFileName(currentPageIndex)
            return [try Export.pdf(title: displayName, fileName: fileName,
                                   pageCount: indices.count) { try content(indices[$0]) }]
        case .png:
            return try indices.map { index in
                try autoreleasepool {
                    Export.png(fileName: pageFileName(index), content: try content(index))
                }
            }
        }
    }
}

/// A finished PDF or PNG, in memory until it is shared.
struct ExportFile {
    /// The file name, without extension.
    let name: String
    let contentType: UTType
    let data: Data

    /// The file name with extension.
    var fullName: String { name + "." + (contentType.preferredFilenameExtension ?? "") }
}

/// Offers finished files in the system share sheet: Save to Files, Print, AirDrop, Mail and
/// so on. The files are written to a temporary folder first, so the sheet never has to ask
/// for them while it opens. (A `ShareLink` whose file was made on request froze the app for
/// about 6 seconds: see docs/notebooks.md.)
@MainActor enum ShareSheet {
    private static var folder: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Export", isDirectory: true)
    }

    /// Writes the files and shows the share sheet, pointing at `anchor`. `onFinish` is told
    /// whether the files were sent or saved somewhere, or the error that stopped them.
    static func present(_ files: [ExportFile], from anchor: UIView,
                        onFinish: @escaping @MainActor (Result<Bool, Error>) -> Void) throws {
        guard var presenter = anchor.window?.rootViewController else { return }
        while let next = presenter.presentedViewController, !next.isBeingDismissed { presenter = next }
        // Only one export is shared at a time, so anything left in the folder is finished.
        try? FileManager.default.removeItem(at: folder)
        let exportFolder = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: exportFolder, withIntermediateDirectories: true)
        let urls = try files.map { file in
            let url = exportFolder.appendingPathComponent(file.fullName)
            try file.data.write(to: url)
            return url
        }
        let controller = UIActivityViewController(activityItems: urls, applicationActivities: nil)
        controller.popoverPresentationController?.sourceView = anchor
        controller.popoverPresentationController?.sourceRect = anchor.bounds
        controller.completionWithItemsHandler = { _, completed, _, error in
            MainActor.assumeIsolated {
                try? FileManager.default.removeItem(at: exportFolder)
                onFinish(error.map { .failure($0) } ?? .success(completed))
            }
        }
        presenter.present(controller, animated: true)
    }
}

/// An invisible view behind the Export button, for the share sheet to point at.
struct ShareSheetAnchor: UIViewRepresentable {
    let onCreate: (UIView) -> Void

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        onCreate(view)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}
