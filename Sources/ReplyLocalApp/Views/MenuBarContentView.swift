import SwiftUI
import ReplyLocalCore

/// Compact menu-bar popover (CAP-5): quick access to recent conversations and the
/// main window.
struct MenuBarContentView: View {
    @ObservedObject var state: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("ReplyLocal").font(.headline)
                Spacer()
                PrivacyBadge(compact: true)
            }
            Divider()

            if state.fdaStatus == .granted && !state.conversations.isEmpty {
                Text("Recent conversations")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(state.conversations.prefix(5)) { conversation in
                    Button {
                        state.selectedConversationID = conversation.id
                        openMain()
                        state.generate()
                    } label: {
                        HStack {
                            Image(systemName: conversation.isGroup ? "person.3" : "person")
                            Text(conversation.title).lineLimit(1)
                            Spacer()
                        }
                    }
                    .buttonStyle(.plain)
                }
            } else {
                Text(state.fdaStatus == .granted
                     ? "No recent conversations."
                     : "Enable Full Disk Access to see conversations.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Divider()
            Button {
                state.quickDraftForFocusedConversation()
            } label: {
                HStack {
                    Label("Draft for focused Messages chat", systemImage: "sparkles")
                    Spacer()
                    Text(GlobalHotkey.displayName).foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            .help("Reads the conversation currently open in Messages and drafts replies (Flow C).")

            Button { openMain() } label: {
                Label("Open ReplyLocal", systemImage: "macwindow")
            }
            .buttonStyle(.plain)
            SettingsLink { Label("Settings…", systemImage: "gearshape") }
                .buttonStyle(.plain)
            Button { NSApp.terminate(nil) } label: {
                Label("Quit", systemImage: "power")
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .frame(width: 290)
        .onAppear { state.refresh() }
    }

    private func openMain() {
        openWindow(id: "main")
        NSApp.activate()
    }
}
