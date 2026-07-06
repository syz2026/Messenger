import SwiftUI
import ReplyLocalCore

/// One editable draft with the AI-generated label (FR-19) and iOS hand-off
/// actions: Copy, and open Messages with the draft pre-filled.
struct MobileDraftCard: View {
    let draft: Draft
    let isStreaming: Bool
    let onEdit: (String) -> Void
    let onCopy: () -> Void
    let onMessages: () -> Void

    @State private var editedText: String
    @FocusState private var isFocused: Bool

    init(draft: Draft, isStreaming: Bool,
         onEdit: @escaping (String) -> Void,
         onCopy: @escaping () -> Void,
         onMessages: @escaping () -> Void) {
        self.draft = draft
        self.isStreaming = isStreaming
        self.onEdit = onEdit
        self.onCopy = onCopy
        self.onMessages = onMessages
        _editedText = State(initialValue: draft.text)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Label(draft.tone.displayName, systemImage: draft.tone.systemImage)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                HStack(spacing: 4) {
                    Image(systemName: "sparkles")
                    Text("AI-generated · review before sending")
                }
                .font(.caption2)
                .foregroundStyle(.tertiary)
            }

            TextEditor(text: $editedText)
                .font(.body)
                .frame(minHeight: 56)
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(.background.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
                .focused($isFocused)
                .disabled(isStreaming)
                .onChange(of: editedText) { _, newValue in
                    // Only propagate genuine user edits; streamed updates sync below.
                    if isFocused && !isStreaming { onEdit(newValue) }
                }
                .onChange(of: draft.text) { _, newValue in
                    if isStreaming || !isFocused { editedText = newValue }
                }
                .accessibilityLabel("Draft reply, \(draft.tone.displayName) tone, editable")

            HStack(spacing: 8) {
                Button(action: onCopy) {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                .buttonStyle(.borderedProminent)
                .disabled(isStreaming || editedText.isEmpty)

                Button(action: onMessages) {
                    Label("Messages", systemImage: "message")
                }
                .buttonStyle(.bordered)
                .disabled(isStreaming || editedText.isEmpty)
                .accessibilityHint("Opens Messages with this draft pre-filled in a new message")

                Spacer()
            }
        }
        .padding(14)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
    }
}
