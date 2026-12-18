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
                        .environmentObject(library)
                        .id(ObjectIdentifier(notebook))
                } else {
                    LibraryView(library: library)
                }
            }
            // Light everywhere, library included. PencilKit adapts ink to dark mode (black
            // turns white) and caches what it rendered, so switching appearance between the
            // library and a page left blocks of white ink on the page.
            .preferredColorScheme(.light)
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { library.saveOpenNotebook() }
                if phase == .active { library.purgeExpired() }
            }
        }
    }
}
