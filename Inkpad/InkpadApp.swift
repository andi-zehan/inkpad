import SwiftUI

@main
struct InkpadApp: App {
    @StateObject private var model = NotebookModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            InkpadView(notebook: model)
                .onChange(of: scenePhase) { _, phase in
                    if phase != .active {
                        model.saveNow()
                    }
                }
        }
    }
}
