import Foundation
import CoreGraphics
import ReplyLocalCore

// Ported from the iOS MVP's XCTest suites (ConversationParserTests +
// ConversationContextTests), targeting the Core `ConversationParser` /
// `ParsedConversation` types.

// Vision boundingBox convention: origin bottom-left, y grows upward.
private func line(_ text: String, x: CGFloat, y: CGFloat, width: CGFloat) -> RecognizedLine {
    RecognizedLine(text: text, boundingBox: CGRect(x: x, y: y, width: width, height: 0.05))
}

private func parsed(_ messages: [ConversationMessage]) -> ParsedConversation {
    ParsedConversation(messages: messages, source: .text)
}

func runVisionParsingTests() {
    let parser = ConversationParser()

    // MARK: - ConversationParser

    T.group("ocr parser: left-aligned is incoming, right-aligned is outgoing") {
        T.eq(parser.senderFor(CGRect(x: 0.05, y: 0.5, width: 0.4, height: 0.05)), .incoming)
        T.eq(parser.senderFor(CGRect(x: 0.55, y: 0.5, width: 0.4, height: 0.05)), .outgoing)
    }

    T.group("ocr parser: centered is unknown") {
        T.eq(parser.senderFor(CGRect(x: 0.30, y: 0.5, width: 0.4, height: 0.05)), .unknown)
    }

    T.group("ocr parser: orders top-to-bottom and finds latest incoming") {
        let lines = [
            line("Are we still on?", x: 0.05, y: 0.80, width: 0.4),   // them (top)
            line("Yes!", x: 0.60, y: 0.60, width: 0.3),               // me
            line("Great, see you at 7", x: 0.05, y: 0.40, width: 0.5) // them (bottom)
        ]
        let context = parser.parse(lines: lines)
        T.eq(context.messages.first?.text, "Are we still on?")
        T.eq(context.messages.last?.text, "Great, see you at 7")
        T.eq(context.latestIncoming, "Great, see you at 7")
    }

    T.group("ocr parser: filters chrome lines") {
        let lines = [
            line("3:42 PM", x: 0.40, y: 0.90, width: 0.2),
            line("Delivered", x: 0.70, y: 0.10, width: 0.2),
            line("Hey!", x: 0.05, y: 0.50, width: 0.2)
        ]
        T.eq(parser.parse(lines: lines).messages.map(\.text), ["Hey!"])
    }

    T.group("ocr parser: filters low-confidence lines at the boundary") {
        let lines = [
            RecognizedLine(text: "garbage", boundingBox: CGRect(x: 0.05, y: 0.8, width: 0.4, height: 0.05), confidence: 0.29),
            RecognizedLine(text: "kept", boundingBox: CGRect(x: 0.05, y: 0.5, width: 0.4, height: 0.05), confidence: 0.3)
        ]
        T.eq(parser.parse(lines: lines).messages.map(\.text), ["kept"])
    }

    T.group("ocr parser: merges adjacent same-sender lines") {
        let lines = [
            line("Hey, I was thinking", x: 0.05, y: 0.802, width: 0.5),
            line("maybe we grab lunch?", x: 0.05, y: 0.760, width: 0.5)
        ]
        let context = parser.parse(lines: lines)
        T.eq(context.messages.count, 1)
        T.eq(context.messages.first?.text, "Hey, I was thinking maybe we grab lunch?")
        T.eq(context.messages.first?.sender, .incoming)
    }

    // MARK: - ParsedConversation

    T.group("parsed conversation: latestIncoming skips empty latest, falls back to earlier incoming") {
        let ctx = parsed([
            ConversationMessage(sender: .incoming, text: "First hello"),
            ConversationMessage(sender: .outgoing, text: "hi"),
            ConversationMessage(sender: .incoming, text: "   ")
        ])
        T.eq(ctx.latestIncoming, "First hello")
    }

    T.group("parsed conversation: latestIncoming falls back to unknown when no incoming") {
        let ctx = parsed([
            ConversationMessage(sender: .outgoing, text: "hi"),
            ConversationMessage(sender: .unknown, text: "who dis")
        ])
        T.eq(ctx.latestIncoming, "who dis")
    }

    T.group("parsed conversation: latestIncoming prefers incoming over later unknown") {
        let ctx = parsed([
            ConversationMessage(sender: .incoming, text: "Lunch tomorrow?"),
            ConversationMessage(sender: .unknown, text: "system row")
        ])
        T.eq(ctx.latestIncoming, "Lunch tomorrow?")
    }

    T.group("parsed conversation: latestIncoming nil when nothing replyable") {
        let ctx = parsed([
            ConversationMessage(sender: .outgoing, text: "hi"),
            ConversationMessage(sender: .incoming, text: "  ")
        ])
        T.expect(ctx.latestIncoming == nil, "expected nil latestIncoming")
    }

    T.group("parsed conversation: whitespace-only context isEmpty") {
        T.expect(parsed([ConversationMessage(sender: .incoming, text: " \n ")]).isEmpty)
        T.expect(!parsed([ConversationMessage(sender: .incoming, text: "hey")]).isEmpty)
    }

    T.group("parsed conversation: fromIncomingText builds a single incoming message") {
        let ctx = ParsedConversation.fromIncomingText("You up?", source: .sharedText)
        T.eq(ctx.messages.count, 1)
        T.eq(ctx.messages.first?.sender, .incoming)
        T.eq(ctx.source, .sharedText)
        T.eq(ctx.latestIncoming, "You up?")
    }

    // MARK: - Bridge to Core ConversationContext

    T.group("parsed conversation: bridge preserves order, direction, and skips blanks") {
        let ctx = parsed([
            ConversationMessage(sender: .incoming, text: "a"),
            ConversationMessage(sender: .outgoing, text: "b"),
            ConversationMessage(sender: .unknown, text: "c"),
            ConversationMessage(sender: .incoming, text: "   ")
        ]).toConversationContext()
        T.eq(ctx.turns.map(\.text), ["a", "b", "c"])
        T.eq(ctx.turns.map(\.direction), [.incoming, .outgoing, .incoming])  // unknown → incoming
        T.eq(ctx.latestInbound?.text, "c")
        T.expect(ManualContext.isManual(ctx.conversation), "bridged contexts must never be insert targets")
    }

    T.group("parsed conversation: bridge feeds PromptBuilder with attributed transcript") {
        let ctx = parsed([
            ConversationMessage(sender: .incoming, text: "Want to grab dinner Friday?"),
            ConversationMessage(sender: .outgoing, text: "Sounds fun")
        ]).toConversationContext()
        let transcript = PromptBuilder().transcript(for: ctx)
        T.eq(transcript, "Them: Want to grab dinner Friday?\nYou: Sounds fun")
    }

    T.group("parsed conversation: empty bridge produces placeholder multi-draft prompt") {
        let ctx = parsed([ConversationMessage(sender: .incoming, text: "  ")]).toConversationContext()
        let user = PromptBuilder().multiDraftUserPrompt(for: DraftRequest(context: ctx, tone: .warm, count: 3))
        T.expect(user.contains("Them: (no text detected)"), "placeholder expected, got: \(user)")
    }
}
