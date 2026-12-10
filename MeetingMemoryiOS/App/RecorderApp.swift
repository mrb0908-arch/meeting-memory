import SwiftUI

@main
struct RecorderApp: App {
    @State private var model = RecorderModel.makeDefault()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RecorderView()
                .environment(model)
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { model.uploadPending() }
                }
        }
    }
}
