import Foundation

/// One line of a conversation, with best-effort attribution of who sent it.
/// Produced by `ConversationParser` from screenshot OCR and edited by the user
/// in the review step before drafting.
public struct ConversationMessage: Identifiable, Hashable, Sendable {
    public enum Sender: String, Codable, Sendable {
        /// The other person — the message(s) we are replying to.
        case incoming
        /// The user of this device.
        case outgoing
        /// Attribution unknown (e.g. ambiguous OCR result).
        case unknown
    }

    public let id: UUID
    public var sender: Sender
    public var text: String

    public init(id: UUID = UUID(), sender: Sender, text: String) {
        self.id = id
        self.sender = sender
        self.text = text
    }
}

/// A lightweight, editable conversation built from OCR or pasted/shared text —
/// the input to the screenshot review step. Convert it with
/// `toConversationContext()` before building a `DraftRequest`.
public struct ParsedConversation: Hashable, Sendable {
    public enum Source: String, Sendable {
        case text
        case screenshot
        case sharedText
    }

    public var messages: [ConversationMessage]
    public var source: Source

    public init(messages: [ConversationMessage], source: Source) {
        self.messages = messages
        self.source = source
    }

    /// The most recent incoming message — the thing the user is replying to.
    public var latestIncoming: String? {
        // Most-recent non-empty incoming message; skipping blanks means a cleared
        // latest line (after the review/edit step) falls through to an earlier one.
        if let text = messages.reversed().lazy
            .filter({ $0.sender == .incoming })
            .compactMap({ $0.text.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty })
            .first {
            return text
        }
        // Fall back to the last non-empty, non-outgoing message.
        return messages.reversed().lazy
            .filter { $0.sender != .outgoing }
            .compactMap { $0.text.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty }
            .first
    }

    public var isEmpty: Bool {
        messages.allSatisfy { $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// Build a context from a single block of incoming text (paste / share).
    public static func fromIncomingText(_ text: String, source: Source = .text) -> ParsedConversation {
        ParsedConversation(
            messages: [ConversationMessage(sender: .incoming, text: text)],
            source: source
        )
    }

    /// Bridge into the chat.db-shaped `ConversationContext` used by
    /// `DraftRequest`/`PromptBuilder`. Blank messages are skipped so a cleared
    /// review row can't leak a bare "Them:" line into the prompt; `unknown`
    /// senders are treated as incoming (the conservative default — replying to
    /// content as if it came from the other person). The synthesized
    /// conversation is marked manual so it is never an insert/send target.
    public func toConversationContext(senderName: String = "Them") -> ConversationContext {
        let conversation = Conversation(
            id: ManualContext.manualChatID,
            guid: "manual-\(source.rawValue)",
            chatIdentifier: senderName,
            displayName: senderName,
            participants: [Participant(handle: senderName, displayName: senderName)]
        )
        let base = Date()
        var turns: [ChatMessage] = []
        for (index, message) in messages.enumerated() {
            guard let body = message.text.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty else { continue }
            let outgoing = message.sender == .outgoing
            turns.append(ChatMessage(
                id: Int64(index),
                text: body,
                // Sequential dates preserve on-screen order after the context sorts.
                date: base.addingTimeInterval(TimeInterval(index)),
                direction: outgoing ? .outgoing : .incoming,
                senderHandle: outgoing ? nil : senderName
            ))
        }
        return ConversationContext(conversation: conversation, turns: turns)
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
