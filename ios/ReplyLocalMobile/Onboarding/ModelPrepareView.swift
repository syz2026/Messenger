import SwiftUI
import ReplyLocalCore

/// Drives the compact model's one-time download/load (FR-1): size disclosure,
/// explicit user consent, progress, and ready state. The weights come from the
/// same MLX loader the generator uses, so there is exactly one on-disk copy.
struct ModelPrepareView: View {
    @ObservedObject var state: MobileAppState
    var onReady: (() -> Void)?

    private enum Phase: Equatable {
        case notReady
        case preparing
        case ready
        case failed(String)
    }

    @State private var phase: Phase = .notReady

    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: "arrow.down.circle")
                .font(.system(size: 52))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)

            VStack(spacing: 6) {
                Text(ModelTier.compact.modelName + " · 4-bit")
                    .font(.title3.weight(.semibold))
                Text("About \(ByteCountFormatter.string(fromByteCount: ModelTier.compact.approxDownloadBytes, countStyle: .file)) · downloads once")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)

            stateContent
                .frame(maxWidth: .infinity)

            Spacer(minLength: 0)
            PrivacyFooter()
        }
        .padding(24)
        .onAppear {
            if state.modelPrepared || state.engine != .gemmaCompact { phase = .ready }
        }
    }

    @ViewBuilder
    private var stateContent: some View {
        switch phase {
        case .notReady:
            VStack(spacing: 12) {
                Button(action: begin) {
                    Text("Download model")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                Text("Wi-Fi recommended.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

        case .preparing:
            VStack(spacing: 10) {
                ProgressView()
                Text("Downloading and preparing…")
                    .foregroundStyle(.secondary)
                Text("This is a one-time step; keep the app open.")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Downloading and preparing the model")

        case .ready:
            VStack(spacing: 12) {
                Label(readyLabel, systemImage: "checkmark.circle.fill")
                    .font(.headline)
                    .foregroundStyle(.green)
                if onReady != nil {
                    Button(action: { onReady?() }) {
                        Text("Continue").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
            }

        case .failed(let message):
            VStack(spacing: 12) {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button(action: begin) {
                    Text("Try again").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        }
    }

    private var readyLabel: String {
        switch state.engine {
        case .gemmaCompact: return "Model ready"
        case .appleIntelligence: return "Nothing to download — Apple Intelligence is built in"
        case .demo: return "Nothing to download in demo mode"
        }
    }

    private func begin() {
        phase = .preparing
        Task { @MainActor in
            do {
                try await state.prepareModel()
                phase = .ready
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }
}
