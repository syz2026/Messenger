import SwiftUI
import ReplyLocalCore

/// Settings: writing-style examples (used in the prompt) and the privacy story.
struct MobileSettingsView: View {
    @ObservedObject var state: MobileAppState
    @Environment(\.dismiss) private var dismiss
    @State private var newExample = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if state.styleExamples.isEmpty {
                        Text("Add a few examples of how you write, and drafts will match your style.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(Array(state.styleExamples.enumerated()), id: \.offset) { index, example in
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

                Section {
                    LabeledContent("Engine", value: engineName)
                    LabeledContent("Privacy", value: "No message content ever leaves this iPhone.")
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
}
