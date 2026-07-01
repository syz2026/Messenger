import Foundation

/// Direction of a message relative to the local user.
public enum MessageDirection: String, Codable, Sendable {
    case incoming
    case outgoing
}

/// A conversation participant, identified by their Messages handle
/// (a phone number or email address).
public struct Participant: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String { handle }
    public let handle: String
    public var displayName: String?

    public init(handle: String, displayName: String? = nil) {
        self.handle = handle
        self.displayName = displayName
    }

    /// Best available human-readable name (display name if known, else the raw handle).
    public var bestName: String {
        if let displayName, !displayName.isEmpty { return displayName }
        return handle
    }
}

/// A single message turn within a conversation.
public struct ChatMessage: Codable, Equatable, Sendable, Identifiable {
    public let id: Int64
    public let text: String
    public let date: Date
    public let direction: MessageDirection
    /// Handle of the sender for incoming messages; `nil` for messages from the local user.
    public let senderHandle: String?
    public let service: String?

    public init(id: Int64,
                text: String,
                date: Date,
                direction: MessageDirection,
                senderHandle: String? = nil,
                service: String? = nil) {
        self.id = id
        self.text = text
        self.date = date
        self.direction = direction
        self.senderHandle = senderHandle
        self.service = service
    }
}

/// A conversation (1:1 or group) read from the Messages database.
public struct Conversation: Codable, Equatable, Sendable, Identifiable {
    /// `chat.ROWID` — stable within a single database, used as the safety-guard key.
    public let id: Int64
    public let guid: String
    public let chatIdentifier: String
    /// User-assigned group name (`chat.display_name`); usually empty for 1:1 chats.
    public let displayName: String?
    public let participants: [Participant]
    public let service: String?
    public let lastMessageDate: Date?
    public let lastMessagePreview: String?
    public let lastMessageDirection: MessageDirection?

    public init(id: Int64,
                guid: String,
                chatIdentifier: String,
                displayName: String? = nil,
                participants: [Participant] = [],
                service: String? = nil,
                lastMessageDate: Date? = nil,
                lastMessagePreview: String? = nil,
                lastMessageDirection: MessageDirection? = nil) {
        self.id = id
        self.guid = guid
        self.chatIdentifier = chatIdentifier
        self.displayName = displayName
        self.participants = participants
        self.service = service
        self.lastMessageDate = lastMessageDate
        self.lastMessagePreview = lastMessagePreview
        self.lastMessageDirection = lastMessageDirection
    }

    public var isGroup: Bool { participants.count > 1 }

    /// Best-effort conversation title for display and recipient confirmation.
    public var title: String {
        if let displayName, !displayName.isEmpty { return displayName }
        if participants.count == 1 { return participants[0].bestName }
        if !participants.isEmpty {
            return participants.map(\.bestName).joined(separator: ", ")
        }
        return chatIdentifier
    }
}

/// The assembled context fed to the model for a conversation (FR-6).
///
/// `turns` are stored in chronological (ascending) order with sender attribution.
public struct ConversationContext: Equatable, Sendable {
    public let conversation: Conversation
    public let turns: [ChatMessage]

    public init(conversation: Conversation, turns: [ChatMessage]) {
        self.conversation = conversation
        self.turns = turns.sorted { $0.date < $1.date }
    }

    /// The most recent message *from the other party* — the thing a draft should answer.
    public var latestInbound: ChatMessage? {
        turns.last { $0.direction == .incoming }
    }
}
