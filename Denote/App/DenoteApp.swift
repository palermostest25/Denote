import SwiftData
import SwiftUI

@main
struct DenoteApp: App {
    @StateObject private var model = AppModel.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(model.settings)
                .environmentObject(model.recorder)
                .environmentObject(model.queue)
                .modelContainer(model.container)
                .tint(.accentColor)
                .task { model.onLaunch() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                model.queue.resume()
                if !model.recorder.state.isActive { model.scanForRecoverables() }
            }
        }
    }
}
