import Foundation

/// Builds the system + user prompts from a conversation context (FR-6) and the
/// selected tone/modifiers (FR-9). Kept pure and testable; the generator just
/// feeds these strings to the model.
public struct PromptBuilder: Sendable {
    public var maxTurns: Int

    public init(maxTurns: Int = 20) {
        self.maxTurns = maxTurns
    }

    public func systemPrompt(for request: DraftRequest) -> String {
        var lines: [String] = [
            "You are helping the user reply to a personal or work text message.",
            "Write a single reply, in the first person, as if you are the user.",
            "Output ONLY the reply text — no quotation marks, no preamble, no labels, no explanations.",
            "Tone: be \(request.tone.instruction).",
        ]
        for modifier in request.modifiers {
            lines.append(modifier.instruction)
        }
        if let language = request.targetLanguage {
            lines.append("Write the reply in \(language).")
        }
        if !request.styleExamples.isEmpty {
            lines.append("Match the user's personal writing style. Examples of how the user writes:")
            for example in request.styleExamples.prefix(3) {
                lines.append("- \(example)")
            }
        }
        lines.append("Keep it natural, relevant to the conversation, and appropriately concise.")
        return lines.joined(separator: "\n")
    }

    public func userPrompt(for request: DraftRequest) -> String {
        let context = request.context
        let kind = context.conversation.isGroup ? "group conversation" : "conversation"
        var prompt = "Here is the recent \(kind):\n\n\(transcript(for: context))\n\n"
        if let inbound = context.latestInbound {
            let who = senderLabel(for: inbound, in: context)
            prompt += "Write a reply to \(who)'s most recent message."
        } else {
            prompt += "Write an appropriate next message."
        }
        return prompt
    }

    /// Recent turns with sender attribution (FR-6), oldest first.
    public func transcript(for context: ConversationContext) -> String {
        let turns = context.turns.suffix(max(0, maxTurns))
        return turns.map { message in
            "\(senderLabel(for: message, in: context)): \(message.text)"
        }.joined(separator: "\n")
    }

    private func senderLabel(for message: ChatMessage, in context: ConversationContext) -> String {
        if message.direction == .outgoing { return "You" }
        if context.conversation.isGroup {
            if let handle = message.senderHandle {
                let named = context.conversation.participants.first { $0.handle == handle }
                return named?.bestName ?? handle
            }
            return "Them"
        }
        return "Them"
    }
}
