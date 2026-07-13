import SwiftUI
import ReplyLocalCore

/// App landing screen: gates onboarding, hosts the navigation stack, and routes
/// input capture → (screenshot review) → drafts.
struct MobileRootView: View {
    @ObservedObject var state: MobileAppState
    @State private var showSettings = false

    var body: some View {
        NavigationStack(path: $state.path) {
            InputCaptureView(state: state)
                .navigationTitle("ReplyLocal")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Label("On-device", systemImage: "lock.shield")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("All processing stays on this iPhone")
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { showSettings = true } label: {
                            Image(systemName: "gearshape")
                        }
                        .accessibilityLabel("Settings")
                    }
                }
                .navigationDestination(for: MobileRoute.self) { route in
                    switch route {
                    case .review(let conversation):
                        ScreenshotReviewView(conversation: conversation) { confirmed in
                            state.startDrafts(with: confirmed)
                        }
                    case .drafts(let conversation):
                        DraftsView(state: state, conversation: conversation)
                    }
                }
        }
        .sheet(isPresented: $showSettings) {
            MobileSettingsView(state: state)
        }
        .fullScreenCover(isPresented: Binding(
            get: { !state.hasCompletedOnboarding },
            set: { presented in if !presented { state.hasCompletedOnboarding = true } }
        )) {
            OnboardingView(state: state)
        }
    }
}
