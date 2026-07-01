import SwiftUI
import ReplyLocalCore

/// Fallback input when Full Disk Access isn't granted (FR-7): the user pastes the
/// message they received and ReplyLocal drafts a reply from that text.
struct ManualInputView: View {
    @ObservedObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Manual input", systemImage: "doc.on.clipboard")
                .font(.headline)
            Text("Full Disk Access isn't enabled, so paste the message you want to reply to.")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextEditor(text: $state.manualInputText)
                .font(.body)
                .frame(minHeight: 80)
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(.background.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
                .accessibilityLabel("Paste the received message here")
        }
        .padding(14)
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
    }
}
