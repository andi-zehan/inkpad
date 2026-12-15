import Foundation
import PencilKit

struct DrawingStore {
    let url: URL

    func load() throws -> PKDrawing? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try PKDrawing(data: Data(contentsOf: url))
    }

    func save(_ drawing: PKDrawing) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try drawing.dataRepresentation().write(to: url, options: .atomic)
    }
}
