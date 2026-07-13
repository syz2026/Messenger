import SwiftUI
import ReplyLocalCore

/// Settings: drafting preferences (default tone, drafts per request),
/// writing-style examples (used in the prompt), the engine, and the privacy story.
struct MobileSettingsView: View {
    @ObservedObject var state: MobileAppState
    @Environment(\.dismiss) private var dismiss
    @State private var newExample = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Drafting") {
                    Picker("Default tone", selection: $state.tone) {
                        ForEach(Tone.allCases) { tone in
                            Text(tone.displayName).tag(tone)
                        }
                    }
                    Stepper(value: $state.draftCount, in: 2...4) {
                        LabeledContent("Drafts per request", value: "\(state.draftCount)")
                    }
                }

                Section {
                    if state.styleExamples.isEmpty {
                        Text("Add a few examples of how you write, and drafts will match your style.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(Array(state.styleExamples.enumerated()), id: \.offset) { _, example in
                        Text(example)
                    }
                    .onDelete { offsets in
                        state.styleExamples.remove(atOffsets: offsets)
                    }
                    HStack {
                        TextField("e.g. \u{201C}sounds good, see u then!\u{201D}", text: $newExample)
                        Button("Add") {
                            let trimmed = newExample.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmed.isEmpty else { return }
                            state.styleExamples.append(trimmed)
                            newExample = ""
                        }
                        .disabled(newExample.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                } header: {
                    Text("Your writing style")
                }

                if state.engine == .gemmaCompact {
                    Section("Model") {
                        LabeledContent("Model", value: ModelTier.compact.modelName + " · 4-bit")
                        if state.needsModelDownload {
                            NavigationLink {
                                ModelPrepareView(state: state)
                                    .navigationTitle("Download model")
                                    .navigationBarTitleDisplayMode(.inline)
                            } label: {
                                Label("Download model", systemImage: "arrow.down.circle")
                            }
                        } else {
                            LabeledContent("Storage", value: "about \(ByteCountFormatter.string(fromByteCount: ModelTier.compact.approxDownloadBytes, countStyle: .file))")
                        }
                    }
                }

                Section {
                    LabeledContent("Engine", value: engineName)
                    LabeledContent("Version", value: appVersion)
                    LabeledContent("Privacy", value: "No message content ever leaves this iPhone.")
                    if state.engine == .gemmaCompact {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Powered by Google Gemma").font(.subheadline.weight(.semibold))
                            Text("Gemma is provided under the Apache License 2.0 and is subject to the Gemma Prohibited Use Policy. Weights are downloaded from Hugging Face and run on-device.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("About")
                } footer: {
                    Text(engineFooter)
                }
            }
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private var engineName: String {
        switch state.engine {
        case .appleIntelligence: return "Apple Intelligence (on-device)"
        case .gemmaCompact:      return "Gemma 1B compact (on-device)"
        case .demo:              return "Demo generator"
        }
    }

    private var engineFooter: String {
        switch state.engine {
        case .appleIntelligence:
            return "Drafts come from the system on-device model, so the app stays small in memory and downloads no model weights."
        case .gemmaCompact:
            return "This iPhone doesn't support Apple Intelligence, so drafts come from a compact Gemma model running inside the app (~1 GB while active; freed automatically when idle or backgrounded)."
        case .demo:
            return "No on-device model is available in this environment; drafts are deterministic samples."
        }
    }

    private var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—"
        return "\(version) (\(build))"
    }
}
