import SwiftUI
import ReplyLocalCore

/// First-run model step (PRD §7.6, FR-1): recommends a tier from detected memory,
/// shows the download size, and downloads resumably with a progress indicator.
/// Also reused in Settings for switching/removing models (FR-3).
struct ModelDownloadView: View {
    @ObservedObject var manager: ModelManager
    var onRemove: ((ModelTier) -> Void)?

    var body: some View {
        #if QWEN_ENABLED
        VStack(alignment: .leading, spacing: 16) {
            Label("Qwen3.5 0.8B", systemImage: "cpu").font(.title2.weight(.semibold))
            Text("The model is included with this app. Drafts are generated on your Mac, even offline.")
            Label("Trained on synthetic conversations with Qwen4-35B-A3B", systemImage: "checkmark.seal")
                .foregroundStyle(.secondary)
            if let info = QwenModelInfo.bundled {
                LabeledContent("Training examples", value: info.examples.formatted())
                if let step = info.bestStep {
                    LabeledContent("Selected checkpoint", value: "Step \(step)")
                } else {
                    LabeledContent("Training epochs", value: String(info.epochs))
                }
            } else {
                Label("Model information unavailable", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            Divider()
            Text("Tell ReplyLocal what you want to say, then pick a tone. Review names, times and commitments before sending.")
                .font(.callout)
        }
        .frame(maxWidth: 422, alignment: .leading)
        .padding(24)
        #else
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("On-device model")
                    .font(.title2.weight(.semibold))
                Text("Detected \(memoryString) of memory. Recommended tier: \(manager.recommendedTier.displayName).")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Picker("Quality tier", selection: tierBinding) {
                ForEach(manager.selectableTiers) { tier in
                    Text("\(tier.displayName) — \(tier.modelName)").tag(tier)
                }
            }
            .pickerStyle(.radioGroup)
            // A tier switch mid-download is how a captured, in-progress
            // download can complete and mark the newly-selected, undownloaded
            // tier as installed (defect C) — disable the picker while busy.
            .disabled(manager.isBusy)

            tierDetail(manager.selectedTier)

            statusSection
        }
        .padding(24)
        .frame(width: 480)
        #endif
    }

    private var tierBinding: Binding<ModelTier> {
        Binding(get: { manager.selectedTier }, set: { manager.select($0) })
    }

    @ViewBuilder
    private func tierDetail(_ tier: ModelTier) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(tier.summary)
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack(spacing: 16) {
                Label(byteString(tier.approxDownloadBytes), systemImage: "arrow.down.circle")
                Label("\(tier.contextWindow) context", systemImage: "text.alignleft")
                Label("Apache-2.0", systemImage: "checkmark.seal")
            }
            .font(.caption)
            .foregroundStyle(.tertiary)
        }
        .padding(12)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder
    private var statusSection: some View {
        // Takes priority over `manager.state`, which can still read a stale
        // `.installed`/`.idle` for the whole wipe (deleteAllLocalData() only
        // forces `.cancelling` if a download happened to be active) — without
        // this check the Install/Remove button below would stay live and
        // clickable while model files are being unlinked.
        if manager.isResetting {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Deleting local data…").foregroundStyle(.secondary)
            }
        } else {
            switch manager.state {
            case .idle:
                Button {
                    manager.startDownload()
                } label: {
                    Label("Download \(manager.selectedTier.modelName)", systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(.borderedProminent)

            case .listing:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Preparing download…").foregroundStyle(.secondary)
                }

            case .downloading(let fraction):
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: fraction)
                    HStack {
                        Text("\(Int(fraction * 100))% downloaded")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Cancel") { manager.cancelDownload() }
                            .controlSize(.small)
                    }
                }

            case .verifying:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Verifying integrity…").foregroundStyle(.secondary)
                }

            case .cancelling:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Cancelling…").foregroundStyle(.secondary)
                }

            case .installed:
                HStack(spacing: 10) {
                    Label("Installed", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(byteString(manager.sizeOnDisk(manager.selectedTier)))
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Remove", role: .destructive) {
                        if let onRemove {
                            onRemove(manager.selectedTier)
                        } else {
                            manager.remove(manager.selectedTier)
                        }
                    }
                    .controlSize(.small)
                }

            case .failed(let message):
                VStack(alignment: .leading, spacing: 6) {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.callout)
                    Button("Try again") { manager.startDownload() }
                        .controlSize(.small)
                }
            }
        }
    }

    private var memoryString: String {
        String(format: "%.0f GB", manager.physicalMemoryGB)
    }

    private func byteString(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
