import SwiftUI
import ReplyLocalCore

/// A single draft card: AI-labeled text with inline edit (FR-10), copy, and the
/// iOS Messages hand-off (opens a composer with the draft pre-filled).
struct DraftCardView: View {
    let draft: Draft
    let isStreaming: Bool
    let onCopy: () -> Void
    let onMessages: () -> Void
    let onSave: (String) -> Void

    @State private var isEditing = false
    @State private var editText = ""
    @State private var didCopy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                AIBadge()
                Label(draft.tone.displayName, systemImage: draft.tone.systemImage)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                if draft.isEdited {
                    Text("Edited").font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
            }

            if isEditing {
                TextField("Draft", text: $editText, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(2...12)
            } else {
                Text(draft.text.isEmpty ? " " : draft.text)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            actions
        }
        .padding(16)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
        // `.contain` (not `.combine`) so the Edit/Copy buttons remain individually
        // focusable/activatable by VoiceOver; the draft Text and AI badge are read
        // as the card's content.
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var actions: some View {
        if isEditing {
            HStack {
                Button("Cancel") { isEditing = false }
                    .buttonStyle(.bordered)
                Spacer()
                Button("Save") {
                    onSave(editText)
                    isEditing = false
                }
                .buttonStyle(.borderedProminent)
            }
        } else {
            HStack {
                Button {
                    editText = draft.text
                    isEditing = true
                } label: {
                    Label("Edit", systemImage: "pencil")
                }
                .buttonStyle(.bordered)
                .disabled(isStreaming || draft.text.isEmpty)

                Spacer()

                Button(action: onMessages) {
                    Label("Messages", systemImage: "message")
                }
                .buttonStyle(.bordered)
                .disabled(isStreaming || draft.text.isEmpty)
                .accessibilityHint("Opens Messages with this draft pre-filled in a new message")

                Button(action: copy) {
                    Label(didCopy ? "Copied" : "Copy", systemImage: didCopy ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.borderedProminent)
                .disabled(isStreaming || draft.text.isEmpty)
                .accessibilityLabel(didCopy ? "Copied" : "Copy draft")
            }
        }
    }

    private func copy() {
        onCopy()
        withAnimation { didCopy = true }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            withAnimation { didCopy = false }
        }
    }
}
