import SwiftUI
import ReplyLocalCore

@main
struct ReplyLocalMobileApp: App {
    @StateObject private var state: MobileAppState
    @Environment(\.scenePhase) private var scenePhase

    init() {
        Diagnostics.install()
        _state = StateObject(wrappedValue: MobileAppState())
    }

    var body: some Scene {
        WindowGroup {
            MobileRootView(state: state)
                .onOpenURL { url in
                    state.handle(url: url)
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        state.checkInbox()   // pick up text dropped by the share extension
                    }
                }
        }
    }
}
