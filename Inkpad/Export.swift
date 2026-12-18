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

    /// Keep a private PDF context across suspension points. Only push it onto UIKit's
    /// drawing stack during a single synchronous page render.
    @MainActor
    static func pdf(title: String, fileName: String, pageCount: Int,
                    page: (Int) async throws -> PageContent) async throws -> ExportFile {
        let data = NSMutableData()
        let info = [kCGPDFContextTitle as String: title, kCGPDFContextCreator as String: "Inkpad"]
        guard let consumer = CGDataConsumer(data: data),
              let cg = CGContext(consumer: consumer, mediaBox: nil, info as CFDictionary) else {
            throw CocoaError(.fileWriteUnknown)
        }
        for index in 0..<pageCount {
            let content = try await page(index)
            autoreleasepool {
                let paper = paperSize(for: content.size)
                var box = CGRect(origin: .zero, size: paper)
                cg.beginPage(mediaBox: &box)
                cg.translateBy(x: 0, y: paper.height)
                cg.scaleBy(x: 1, y: -1)
                UIGraphicsPushContext(cg)
                PageView.paper.setFill()
                cg.fill(box)
                let (scale, origin) = placement(of: content.size, on: paper)
                cg.translateBy(x: origin.x, y: origin.y)
                cg.scaleBy(x: scale, y: scale)
                draw(content, paperScale: scale, in: cg)
                UIGraphicsPopContext()
                cg.endPage()
            }
        }
        cg.closePDF()
        return ExportFile(name: fileName, contentType: .pdf, data: data as Data)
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
    /// Emit one finished file at a time. Yield between pages for progress and cancellation.
    func export(_ format: Export.Format, wholeNotebook: Bool,
                progress: (Int, Int) -> Void, emit: (ExportFile) async throws -> Void) async throws {
        guard wholeNotebook ? canExport : canExportCurrentPage else { throw Export.ExportError.unreadablePage }
        let pages = pages
        let first = wholeNotebook ? 0 : currentPageIndex
        let count = wholeNotebook ? pages.count : 1
        let title = displayName
        func content(_ offset: Int) async throws -> Export.PageContent {
            progress(offset + 1, count)
            try await Task.sleep(for: .milliseconds(1))
            try Task.checkCancellation()
            let page = pages[first + offset]
            guard let saved = contentForPage(page) else { throw Export.ExportError.unreadablePage }
            return Export.PageContent(drawing: saved.drawing, photos: saved.photos, size: page.size, paper: page.paper)
        }
        func fileName(_ offset: Int) -> String {
            Export.fileName(for: title, pageNumber: first + offset + 1, pageCount: pages.count)
        }
        switch format {
        case .pdf:
            let name = wholeNotebook ? Export.fileName(for: title) : fileName(0)
            try await emit(Export.pdf(title: title, fileName: name, pageCount: count, page: content))
        case .png:
            for offset in 0..<count {
                let page = try await content(offset)
                try await emit(Export.png(fileName: fileName(offset), content: page))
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

    static func present(_ notebook: NotebookModel, format: Export.Format, wholeNotebook: Bool,
                        from anchor: UIView, progress: (Int, Int) -> Void,
                        onFinish: @escaping @MainActor (Result<Bool, Error>) -> Void) async throws {
        let exportFolder = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: exportFolder, withIntermediateDirectories: true)
        var presented = false
        defer { if !presented { try? FileManager.default.removeItem(at: exportFolder) } }
        var urls: [URL] = []
        try await notebook.export(format, wholeNotebook: wholeNotebook, progress: progress) { file in
            let url = exportFolder.appendingPathComponent(file.fullName)
            try await Task.detached { try file.data.write(to: url) }.value
            urls.append(url)
        }
        try Task.checkCancellation()
        guard var presenter = anchor.window?.rootViewController else { throw CancellationError() }
        while let next = presenter.presentedViewController, !next.isBeingDismissed { presenter = next }
        presented = true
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
