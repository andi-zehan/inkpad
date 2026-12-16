import SwiftUI

@main
struct InkpadApp: App {
    @StateObject private var library = LibraryModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            Group {
                if let notebook = library.openNotebook {
                    InkpadView(notebook: notebook, onClose: { library.closeNotebook() })
                        .id(ObjectIdentifier(notebook))
                } else {
                    LibraryView(library: library)
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { library.saveOpenNotebook() }
            }
        }
    }
}
