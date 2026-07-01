import Foundation

/// Builds a `ConversationContext` from text the user pastes or types, used when
/// Full Disk Access is unavailable (FR-7). Drafting still works from manual input.
public enum ManualContext {
    public static let manualChatID: Int64 = -1

    /// Treats the pasted text as the latest incoming message from `senderName`.
    public static func fromPasted(_ text: String, senderName: String = "Them") -> ConversationContext {
        let conversation = Conversation(
            id: manualChatID,
            guid: "manual",
            chatIdentifier: senderName,
            displayName: senderName,
            participants: [Participant(handle: senderName, displayName: senderName)]
        )
        let message = ChatMessage(
            id: manualChatID,
            text: text,
            date: Date(),
            direction: .incoming,
            senderHandle: senderName
        )
        return ConversationContext(conversation: conversation, turns: [message])
    }

    /// True for conversations that originate from manual input (not the database),
    /// which must never be used as a send/insert recipient target.
    public static func isManual(_ conversation: Conversation) -> Bool {
        conversation.id == manualChatID
    }
}
