import SwiftUI
import ReplyLocalCore

/// First-run flow (PRD §7.6): privacy explainer → model download → permissions.
struct OnboardingView: View {
    @ObservedObject var state: AppState
    @State private var step = 0

    private let lastStep = 2

    var body: some View {
        VStack(spacing: 0) {
            ScrollView { content.padding(28) }
            Divider()
            footer
        }
        .frame(width: 540, height: 560)
    }

    @ViewBuilder
    private var content: some View {
        switch step {
        case 0: welcomeStep
        case 1: ModelDownloadView(manager: state.modelManager, onRemove: state.removeModel)
        default: PermissionsView()
        }
    }

    private var welcomeStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 48))
                .foregroundStyle(.tint)
            Text("Welcome to ReplyLocal")
                .font(.largeTitle.weight(.bold))
            Text("ReplyLocal drafts replies to your Messages conversations using an AI model that runs **entirely on your Mac**. Your messages never leave this device.")
                .font(.title3)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 10) {
                bullet("cpu", "On-device inference with Gemma — no cloud, no subscription.")
                bullet("bubble.left.and.text.bubble.right", "Reads your conversations read-only and drafts contextual replies.")
                bullet("hand.raised", "You always review and decide what to send. Nothing is sent automatically.")
            }
            .padding(.top, 4)
            PrivacyBadge()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func bullet(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundStyle(.tint).frame(width: 24)
            Text(text).foregroundStyle(.secondary)
        }
    }

    private var footer: some View {
        HStack {
            if step > 0 {
                Button("Back") { step -= 1 }
            }
            Spacer()
            Text("Step \(step + 1) of \(lastStep + 1)")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button(step == lastStep ? "Get Started" : "Continue") {
                if step == lastStep { state.completeOnboarding() }
                else { step += 1 }
            }
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.borderedProminent)
        }
        .padding(16)
    }
}
