import PencilKit
import SwiftUI
import UniformTypeIdentifiers

/// Turns a notebook into a PDF: one A4 page per notebook page, with paper, grid, photos,
/// then ink. The grid is vector lines; PencilKit can't export ink as vectors, so ink goes
/// in as an image at `inkPixelsPerPoint`, sharp in print but not selectable.
enum PDFExport {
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

    /// A file name for the notebook: its name without characters file systems refuse.
    static func fileName(for name: String) -> String {
        let cleaned = name.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.controlCharacters))
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        return (cleaned.isEmpty ? "Notebook" : String(cleaned.prefix(120))) + ".pdf"
    }

    /// Writes the PDF to a fresh temporary folder and returns its URL. Pages are loaded one
    /// at a time through `page`, so a long notebook never has every page in memory.
    @MainActor
    static func write(name: String, pageSize: CGSize, pageCount: Int,
                      page: (Int) throws -> (drawing: PKDrawing, photos: [PagePhoto])) throws -> URL {
        let exports = FileManager.default.temporaryDirectory.appendingPathComponent("PDF Export", isDirectory: true)
        // Only the latest export is kept: earlier ones have been shared or abandoned.
        try? FileManager.default.removeItem(at: exports)
        let folder = exports.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(fileName(for: name))

        let paper = paperSize(for: pageSize)
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [kCGPDFContextTitle as String: name, kCGPDFContextCreator as String: "Inkpad"]
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: paper), format: format)
        var failure: Error?
        try renderer.writePDF(to: url) { context in
            for index in 0..<pageCount {
                do {
                    try autoreleasepool {
                        let content = try page(index)
                        context.beginPage()
                        draw(content.drawing, photos: content.photos, pageSize: pageSize, paper: paper, in: context.cgContext)
                    }
                } catch {
                    failure = error
                    return
                }
            }
        }
        if let failure {
            try? FileManager.default.removeItem(at: folder)
            throw failure
        }
        return url
    }

    @MainActor
    private static func draw(_ drawing: PKDrawing, photos: [PagePhoto], pageSize: CGSize, paper: CGSize, in cg: CGContext) {
        let bounds = CGRect(origin: .zero, size: pageSize)
        let (scale, origin) = placement(of: pageSize, on: paper)
        PageView.paper.setFill()
        cg.fill(CGRect(origin: .zero, size: paper))
        cg.translateBy(x: origin.x, y: origin.y)
        cg.scaleBy(x: scale, y: scale)
        cg.clip(to: bounds)

        PageView.drawGrid(in: cg, size: pageSize, lineWidth: gridLineWidth / scale)
        for photo in photos { photo.image.draw(in: photo.frame) }
        // Only the area with ink, so a nearly empty page doesn't carry a page-sized image.
        let inkBounds = drawing.bounds.intersection(bounds).integral
        if !drawing.strokes.isEmpty, !inkBounds.isNull, !inkBounds.isEmpty {
            drawing.lightImage(from: inkBounds, scale: scale * inkPixelsPerPoint).draw(in: inkBounds)
        }
    }
}

extension NotebookModel {
    /// The notebook as a PDF, from the pages in memory, so unsaved changes are included.
    func exportPDF() throws -> URL {
        guard canExport else { throw PDFExport.ExportError.unreadablePage }
        let pages = pages
        return try PDFExport.write(name: name, pageSize: currentPage.size, pageCount: pages.count) { index in
            (pages[index].drawing, pages[index].photos)
        }
    }
}

/// A PDF made only when the share sheet asks for it, so showing the Share button is free.
struct NotebookPDF: Transferable {
    let name: String
    let make: @MainActor @Sendable () throws -> URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .pdf) { pdf in
            SentTransferredFile(try await pdf.make())
        }
        .suggestedFileName { PDFExport.fileName(for: $0.name) }
    }
}
