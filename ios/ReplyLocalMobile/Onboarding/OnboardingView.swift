import SwiftUI
import ReplyLocalCore

/// First-run flow (§7.5): value + privacy explainer; iPhones on the in-process
/// Gemma engine get a model-download step (Foundation Models needs nothing).
struct OnboardingView: View {
    @ObservedObject var state: MobileAppState
    @State private var step: Step = .explainer

    private enum Step { case explainer, download }

    var body: some View {
        NavigationStack {
            Group {
                switch step {
                case .explainer: explainer
                case .download: download
                }
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemGroupedBackground))
        }
    }

    private var explainer: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(spacing: 16) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 64))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text("ReplyLocal")
                    .font(.largeTitle.weight(.bold))
                Text("Everything runs on your phone. Your messages never leave this device.")
                    .font(.title3)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 18) {
                FeatureRow(icon: "lock.fill", title: "Private by design", detail: "Drafting happens on-device. Nothing is sent to a server.")
                FeatureRow(icon: "wifi.slash", title: "Works offline", detail: state.engine == .gemmaCompact
                    ? "Full functionality in airplane mode after a one-time download."
                    : "Drafting uses the on-device system model — no downloads needed.")
                FeatureRow(icon: "hand.raised.fill", title: "You're always in control", detail: "ReplyLocal drafts replies — you review and send them yourself.")
            }
            .padding(.vertical, 32)

            Spacer()

            Button(action: advance) {
                Text("Get started").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .padding(.horizontal, 8)
    }

    private var download: some View {
        VStack(spacing: 0) {
            ModelPrepareView(state: state, onReady: finish)
            Button("I'll do this later", action: finish)
                .font(.subheadline)
                .padding(.bottom, 8)
        }
    }

    private func advance() {
        // Only the in-process Gemma engine has anything to download.
        if state.needsModelDownload {
            step = .download
        } else {
            finish()
        }
    }

    private func finish() {
        state.hasCompletedOnboarding = true
    }
}

private struct FeatureRow: View {
    let icon: String
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(.tint)
                .frame(width: 34)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
