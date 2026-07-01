import SwiftUI
import ReplyLocalCore

/// A single editable draft (FR-11) with an AI-generated label (FR-19) and the
/// insert / copy hand-off actions (FR-13).
struct DraftCardView: View {
    let draft: Draft
    let isStreaming: Bool
    let onEdit: (String) -> Void
    let onInsert: () -> Void
    let onCopy: () -> Void

    @State private var editedText: String
    @FocusState private var isFocused: Bool

    init(draft: Draft, isStreaming: Bool, onEdit: @escaping (String) -> Void,
         onInsert: @escaping () -> Void, onCopy: @escaping () -> Void) {
        self.draft = draft
        self.isStreaming = isStreaming
        self.onEdit = onEdit
        self.onInsert = onInsert
        self.onCopy = onCopy
        _editedText = State(initialValue: draft.text)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Label(draft.tone.displayName, systemImage: draft.tone.systemImage)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                AILabel()
            }

            TextEditor(text: $editedText)
                .font(.body)
                .frame(minHeight: 64)
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(.background.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
                .focused($isFocused)
                .disabled(isStreaming)
                .onChange(of: editedText) { _, newValue in
                    // Only propagate genuine user edits; ignore streamed/synced changes
                    // (which would loop back through @Published drafts during rendering).
                    if isFocused && !isStreaming { onEdit(newValue) }
                }
                .onChange(of: draft.text) { _, newValue in
                    // Keep in sync while streaming or when regenerated.
                    if isStreaming || !isFocused { editedText = newValue }
                }
                .accessibilityLabel("Draft reply, \(draft.tone.displayName) tone, editable")

            HStack(spacing: 8) {
                Button(action: onInsert) {
                    Label("Insert", systemImage: "text.insert")
                }
                .buttonStyle(.borderedProminent)
                .disabled(isStreaming || editedText.isEmpty)
                .help("Place this draft into the Messages compose field (you still review and send).")

                Button(action: onCopy) {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                .disabled(editedText.isEmpty)

                Spacer()
            }
        }
        .padding(14)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct AILabel: View {
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "sparkles")
            Text("AI-generated · review before sending")
        }
        .font(.caption2)
        .foregroundStyle(.tertiary)
        .accessibilityLabel("AI generated, review before sending")
    }
}
