import SwiftUI

@main
struct WatchPTTWatchApp: App {
    @State private var model = WatchAppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .onOpenURL { url in
                    Task { await model.handle(url) }
                }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await model.becameActive() }
            } else {
                // No finger can be on the screen PTT button while the app is
                // not active: end a press-and-hold transmission (the hardware
                // toggle and the reception keep running in the background).
                model.radio.pttReleased()
            }
        }
    }
}

struct RootView: View {
    @Environment(WatchAppModel.self) private var model

    var body: some View {
        switch model.phase {
        case .setup:
            SetupView()
        case .ready:
            RadioView()
        }
    }
}
