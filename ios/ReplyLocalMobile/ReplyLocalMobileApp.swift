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
                .task {
                    state.checkInbox()   // cold start: scenePhase is already .active, onChange won't fire
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        state.checkInbox()   // warm foregrounding after the share extension ran
                    } else if phase == .background {
                        state.unloadForBackground()   // never hold ~1 GB while suspended
                    }
                }
        }
    }
}
