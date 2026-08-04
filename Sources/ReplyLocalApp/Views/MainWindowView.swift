import SwiftUI

/// Main window: conversation list (sidebar) + drafting pane (detail).
struct MainWindowView: View {
    @ObservedObject var state: AppState

    var body: some View {
        NavigationSplitView {
            ConversationListView(state: state)
                .navigationSplitViewColumnWidth(min: 220, ideal: 270)
        } detail: {
            DraftingPaneView(state: state)
                .navigationSplitViewColumnWidth(min: 420, ideal: 560)
        }
        .onAppear {
            state.refresh()
            state.refreshAccessibilityPermission()
            state.installHotkeyIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            state.refresh()
            state.refreshAccessibilityPermission()
            state.installHotkeyIfNeeded()
        }
    }
}
