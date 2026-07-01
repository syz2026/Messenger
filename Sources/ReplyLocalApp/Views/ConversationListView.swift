import SwiftUI
import ReplyLocalCore

/// Sidebar listing recent conversations read from the Messages database (FR-4).
struct ConversationListView: View {
    @ObservedObject var state: AppState

    var body: some View {
        List(selection: $state.selectedConversationID) {
            if state.fdaStatus != .granted {
                fdaPrompt
            }
            Section("Recent") {
                ForEach(state.conversations) { conversation in
                    ConversationRow(conversation: conversation)
                        .tag(conversation.id)
                }
            }
        }
        .listStyle(.sidebar)
        .overlay {
            if state.isLoadingConversations {
                VStack(spacing: 8) {
                    ProgressView()
                    Text("Reading Messages…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .padding()
            } else if state.conversations.isEmpty && state.fdaStatus == .granted {
                Text("No recent conversations found.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding()
            }
        }
        .toolbar {
            ToolbarItem {
                Button { state.refresh() } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help("Refresh conversations")
                .disabled(state.isLoadingConversations)
            }
        }
    }

    private var fdaPrompt: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Full Disk Access needed", systemImage: "externaldrive.badge.exclamationmark")
                .font(.caption.weight(.semibold))
            Text("Enable it to read conversations, or use manual input.")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Button("Open Settings") {
                if let url = URL(string: Permission.fullDiskAccess.settingsURLString) {
                    NSWorkspace.shared.open(url)
                }
            }
            .controlSize(.small)
        }
        .padding(.vertical, 4)
    }
}

private struct ConversationRow: View {
    let conversation: Conversation

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: conversation.isGroup ? "person.3.fill" : "person.crop.circle.fill")
                .font(.title3)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(conversation.title)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                if let preview = conversation.lastMessagePreview {
                    Text(preview)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            if let date = conversation.lastMessageDate {
                Text(date, format: .relative(presentation: .numeric))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}
