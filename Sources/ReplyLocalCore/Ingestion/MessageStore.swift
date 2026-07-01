import Foundation

/// Read-only access to the user's conversations.
///
/// Abstracted behind a protocol (PRD risk R2) so the `chat.db` reader, a mock,
/// and any future source can be swapped without touching the rest of the app.
public protocol MessageStore: Sendable {
    /// Most recently active conversations, newest first.
    func recentConversations(limit: Int) throws -> [Conversation]

    /// A single conversation by its `chat.ROWID`, including participants.
    func conversation(id: Int64) throws -> Conversation?

    /// The most recent `limit` messages in a conversation, returned chronologically.
    func messages(inChat chatID: Int64, limit: Int) throws -> [ChatMessage]
}

public extension MessageStore {
    /// Assembles the model context for a conversation (FR-6): the conversation plus
    /// its last `depth` turns with sender attribution, in chronological order.
    func context(forChat chatID: Int64, depth: Int) throws -> ConversationContext? {
        guard let conversation = try conversation(id: chatID) else { return nil }
        let turns = try messages(inChat: chatID, limit: depth)
        return ConversationContext(conversation: conversation, turns: turns)
    }
}

/// Errors surfaced by concrete `MessageStore` implementations.
public enum MessageStoreError: Error, LocalizedError {
    case databaseUnavailable(path: String)
    case accessDenied(path: String)
    case underlying(Error)

    public var errorDescription: String? {
        switch self {
        case .databaseUnavailable(let path):
            return "The Messages database could not be found at \(path)."
        case .accessDenied(let path):
            return "ReplyLocal needs Full Disk Access to read \(path)."
        case .underlying(let error):
            return error.localizedDescription
        }
    }
}
