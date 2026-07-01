import AppKit
import ReplyLocalCore

/// Fallback hand-off used when Accessibility is not granted (PERM-3): copies the
/// draft to the clipboard and brings Messages forward so the user can paste.
struct ClipboardInserter: DraftHandoff {
    func insert(_ text: String, for conversation: Conversation) async -> HandoffResult {
        await MainActor.run {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            MessagesApp.activate()
        }
        return .copiedToClipboard
    }
}
