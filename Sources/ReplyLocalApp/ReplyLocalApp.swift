import SwiftUI
import ReplyLocalCore

#if !QWEN_ENABLED
@main
#endif
struct ReplyLocalApp: App {
    @StateObject private var state: AppState

    init() {
        Diagnostics.install()
        _state = StateObject(wrappedValue: AppState())
    }

    var body: some Scene {
        Window("ReplyLocal", id: "main") {
            Group {
                if state.showOnboarding {
                    OnboardingView(state: state)
                } else {
                    MainWindowView(state: state)
                        .frame(minWidth: 780, minHeight: 480)
                }
            }
        }
        .defaultSize(width: 940, height: 620)
        .commands {
            CommandGroup(replacing: .newItem) {}  // no "New" — single window app
        }

        MenuBarExtra("ReplyLocal", systemImage: "bubble.left.and.text.bubble.right.fill") {
            MenuBarContentView(state: state)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(state: state)
        }
    }
}
