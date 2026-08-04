import Foundation

/// Result of handing a draft off to Messages.
public enum HandoffResult: Sendable, Equatable {
    /// Text was placed into the Messages compose field (unsent).
    case inserted
    /// Synthesized/direct insertion failed; the draft remains on the clipboard.
    case copiedToClipboard
    /// The draft was copied to the clipboard; direct insertion requires Accessibility permission.
    case accessibilityPermissionRequired
    /// The recipient safety guard blocked the action (FR-15).
    case blockedRecipientMismatch(expected: String, found: String)
    /// Could not complete (e.g. Messages not running).
    case failed(String)

    /// Whether the user must grant Accessibility before direct insertion can succeed.
    public var requiresAccessibilityPermission: Bool {
        switch self {
        case .accessibilityPermissionRequired:
            return true
        case .inserted, .copiedToClipboard, .blockedRecipientMismatch, .failed:
            return false
        }
    }
}

/// Places a chosen draft into Messages without sending it (FR-13). Abstracted so
/// the Accessibility inserter and clipboard fallback are interchangeable (R2).
public protocol DraftHandoff: Sendable {
    /// Insert `text` for `conversation`. Implementations must run the recipient
    /// guard before inserting (FR-15) and never send the message (FR-16).
    func insert(_ text: String, for conversation: Conversation) async -> HandoffResult
}
