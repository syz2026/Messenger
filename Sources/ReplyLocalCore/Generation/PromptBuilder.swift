import Foundation

/// Builds the system + user prompts from a conversation context (FR-6) and the
/// selected tone/modifiers (FR-9). Kept pure and testable; the generator just
/// feeds these strings to the model.
public struct PromptBuilder: Sendable {
    /// A line containing only this marks the boundary between drafts when several
    /// are requested in a single generation pass (see `DraftParser`).
    public static let draftSentinel = "###"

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

    // MARK: - Single-pass multi-draft prompts
    //
    // The iOS MVP proved that asking for all drafts in ONE pass, separated by a
    // sentinel line, is much faster than one generation per draft. `DraftParser`
    // splits the streamed output back into individual drafts.

    public func multiDraftSystemPrompt(for request: DraftRequest) -> String {
        var lines: [String] = [
            "You are helping the user reply to a personal or work text message.",
            "Write each reply in the first person, as a message the user would send to the other person.",
            "Produce exactly \(request.count) distinct reply options that differ in wording and approach.",
            "Separate the options with a line containing only \(Self.draftSentinel).",
            "Output ONLY the reply text — no numbering, labels, quotation marks, explanations, or preamble.",
            "Tone: be \(request.tone.instruction).",
        ]
        for modifier in request.modifiers {
            lines.append(modifier.instruction)
        }
        if let language = request.targetLanguage {
            lines.append("Write every reply in \(language).")
        } else {
            lines.append("Reply in the same language as the most recent incoming message.")
        }
        if !request.styleExamples.isEmpty {
            lines.append("Match the user's personal writing style. Examples of how the user writes:")
            for example in request.styleExamples.prefix(3) {
                lines.append("- \(example)")
            }
        }
        lines.append("Keep each reply natural, ready to send, and appropriately brief for a text message.")
        lines.append("Only use information present in the conversation; never invent specifics.")
        let exampleOptions = [
            "Yes, that works for me!",
            "Sounds great, see you then.",
            "Let me check and get back to you tonight.",
            "Happy to — what time works best?",
        ]
        let exampleBlock = exampleOptions
            .prefix(request.count)
            .joined(separator: "\n\(Self.draftSentinel)\n")
        lines.append("Format your answer exactly like this example (here for \(request.count) options):")
        lines.append(exampleBlock)
        lines.append("Do not write an introduction line. Do not number or label the options.")
        return lines.joined(separator: "\n")
    }

    public func multiDraftUserPrompt(for request: DraftRequest) -> String {
        let body = transcript(for: request.context)
        var lines = [
            "Conversation so far:",
            body.isEmpty ? "Them: (no text detected)" : body,
            "",
            "Write \(request.count) reply options I could send next.",
        ]
        if request.regenerationNonce > 0 {
            lines.append("Offer noticeably different phrasings than an earlier suggestion (variation \(request.regenerationNonce + 1)).")
        }
        return lines.joined(separator: "\n")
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
