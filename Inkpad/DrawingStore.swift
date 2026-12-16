import Foundation
import PencilKit
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

struct DrawingStore {
    let url: URL

    private struct Archive: Codable {
        struct Photo: Codable {
            var id: UUID
            var x: Double
            var y: Double
            var width: Double
            var height: Double
            var image: Data
        }
        var version: Int
        var drawing: Data
        var photos: [Photo]
    }

    func load() throws -> PKDrawing? { try loadPage()?.drawing }

    func loadPage() throws -> (drawing: PKDrawing, photos: [PagePhoto])? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        if let archive = try? PropertyListDecoder().decode(Archive.self, from: data) {
            guard archive.version == 1 else { throw CocoaError(.coderReadCorrupt) }
            let drawing = try PKDrawing(data: archive.drawing)
            let photos = try archive.photos.map { record -> PagePhoto in
                guard let image = PageImage(data: record.image) else { throw CocoaError(.coderReadCorrupt) }
                return PagePhoto(id: record.id, image: image, frame: CGRect(x: record.x, y: record.y, width: record.width, height: record.height), imageData: record.image)
            }
            return (drawing, photos)
        }
        return (try PKDrawing(data: data), [])
    }

    func save(_ drawing: PKDrawing) throws { try savePage(drawing, photos: []) }

    func savePage(_ drawing: PKDrawing, photos: [PagePhoto]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if photos.isEmpty {
            try drawing.dataRepresentation().write(to: url, options: .atomic)
            return
        }
        let records = try photos.map { photo -> Archive.Photo in
            let data = photo.imageData
            guard !data.isEmpty else { throw CocoaError(.coderInvalidValue) }
            return Archive.Photo(id: photo.id, x: photo.frame.minX, y: photo.frame.minY, width: photo.frame.width, height: photo.frame.height, image: data)
        }
        let archive = Archive(version: 1, drawing: drawing.dataRepresentation(), photos: records)
        try PropertyListEncoder().encode(archive).write(to: url, options: .atomic)
    }
}
