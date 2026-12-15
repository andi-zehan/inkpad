import SwiftUI

@main
struct InkpadApp: App {
    @StateObject private var model = InkpadModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            InkpadView(model: model)
                .onChange(of: scenePhase) { _, phase in
                    if phase != .active {
                        model.saveNow()
                    }
                }
        }
    }
}
