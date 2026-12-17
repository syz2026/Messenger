import SwiftUI
import ReplyLocalCore

struct SettingsView: View {
    @ObservedObject var state: AppState

    var body: some View {
        TabView {
            GeneralSettings(state: state)
                .tabItem { Label("General", systemImage: "gearshape") }
            ModelDownloadView(manager: state.modelManager, onRemove: state.removeModel)
                .tabItem { Label("Model", systemImage: "cpu") }
            PermissionsView()
                .tabItem { Label("Permissions", systemImage: "lock.shield") }
            PrivacySettings(state: state)
                .tabItem { Label("Privacy", systemImage: "hand.raised") }
        }
        .frame(width: 540, height: 520)
    }
}

private struct GeneralSettings: View {
    @ObservedObject var state: AppState

    var body: some View {
        Form {
            Picker("Default tone", selection: $state.tone) {
                ForEach(Tone.allCases) { Text($0.displayName).tag($0) }
            }

            Stepper(value: $state.contextDepth, in: 4...50, step: 2) {
                Text("Conversation context: \(state.contextDepth) turns")
            }
            Stepper(value: $state.draftCount, in: 2...4) {
                LabeledContent("Drafts per request", value: "\(state.draftCount)")
            }
            Text("How many recent messages to feed the model. Fewer is more private; more can improve relevance.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Section("Your writing style (optional)") {
                Text("One example message per line. Stored only on this Mac; used to mirror your voice.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextEditor(text: styleBinding)
                    .font(.body)
                    .frame(height: 100)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
            }
        }
        .formStyle(.grouped)
        .padding()
    }

    private var styleBinding: Binding<String> {
        Binding(
            get: { state.styleExamples.joined(separator: "\n") },
            set: { state.styleExamples = $0.split(separator: "\n", omittingEmptySubsequences: true).map(String.init) }
        )
    }
}

private struct PrivacySettings: View {
    @ObservedObject var state: AppState
    @State private var confirmDelete = false

    var body: some View {
        Form {
            Section {
                Label("All inference runs on-device. No message content ever leaves your Mac.",
                      systemImage: "lock.shield.fill")
                    .foregroundStyle(.secondary)
            }
            Section("Local data") {
                Text("Style examples and preferences are saved locally. Drafts stay in memory until you clear them or quit.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button(role: .destructive) {
                    confirmDelete = true
                } label: {
                    Label(state.isDeletingLocalData ? "Deleting local data…" : "Delete all local data",
                          systemImage: "trash")
                }
                .disabled(state.isDeletingLocalData)
                .confirmationDialog("Delete all local ReplyLocal data?",
                                    isPresented: $confirmDelete, titleVisibility: .visible) {
                    Button("Delete everything", role: .destructive) { state.deleteAllLocalData() }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    #if QWEN_ENABLED
                    Text("This permanently clears style examples, directions, drafts, and preferences. The model stays in the app.")
                    #else
                    Text("This removes downloaded models, style examples, drafts, and preferences. It cannot be undone.")
                    #endif
                }
            }
            if let status = state.statusMessage {
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .padding()
    }
}
