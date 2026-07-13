import Foundation
import CoreGraphics

/// A single recognized line of text with its normalized position (Vision
/// convention: origin bottom-left, values 0...1). Kept free of Vision/UIKit so
/// the parser can be unit-tested with synthetic input; the platform OCR layer
/// (`ScreenshotTextExtractor` in the iOS app) maps Vision observations to this.
public struct RecognizedLine: Sendable, Equatable {
    public var text: String
    public var boundingBox: CGRect
    public var confidence: Float

    public init(text: String, boundingBox: CGRect, confidence: Float = 1.0) {
        self.text = text
        self.boundingBox = boundingBox
        self.confidence = confidence
    }
}

/// Turns OCR lines from a chat screenshot into a `ParsedConversation`, guessing
/// who-said-what from horizontal alignment (most chat UIs right-align the user's
/// bubbles and left-align the other person's). The user confirms/edits the
/// result before generating (R4), so best-effort accuracy is acceptable.
public struct ConversationParser: Sendable {
    private static let timestampRegex = try? NSRegularExpression(pattern: "^\\d{1,2}:\\d{2}(\\s?[AaPp][Mm])?$")

    /// Lines whose left/right edge distances differ by less than this are
    /// treated as centered → unknown sender (e.g. system rows).
    public var centeredTolerance: CGFloat = 0.08
    /// Max vertical gap (normalized) for merging adjacent same-sender lines into
    /// one message (same bubble).
    public var mergeGap: CGFloat = 0.04
    /// Drop OCR lines below this confidence (0...1) before parsing, so low-
    /// confidence garbage doesn't reach the draft prompt.
    public var minConfidence: Float = 0.3

    public init() {}

    public func parse(lines: [RecognizedLine], source: ParsedConversation.Source = .screenshot) -> ParsedConversation {
        let usable = lines
            .filter { $0.confidence >= minConfidence }
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .filter { !Self.isChrome($0.text) }

        // Reading order: top to bottom. Vision y grows upward, so larger maxY is higher.
        let ordered = usable.sorted { $0.boundingBox.maxY > $1.boundingBox.maxY }

        var messages: [ConversationMessage] = []
        var lastBox: CGRect?
        for line in ordered {
            let sender = senderFor(line.boundingBox)
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)

            if let previous = messages.last,
               previous.sender == sender,
               sender != .unknown,
               let lastBox,
               (lastBox.minY - line.boundingBox.maxY) <= mergeGap {
                messages[messages.count - 1].text += " " + text
            } else {
                messages.append(ConversationMessage(sender: sender, text: text))
            }
            lastBox = line.boundingBox
        }

        return ParsedConversation(messages: messages, source: source)
    }

    public func senderFor(_ box: CGRect) -> ConversationMessage.Sender {
        let distanceFromLeft = box.minX
        let distanceFromRight = 1 - box.maxX
        if abs(distanceFromLeft - distanceFromRight) < centeredTolerance {
            return .unknown
        }
        return distanceFromRight < distanceFromLeft ? .outgoing : .incoming
    }

    /// Drop common chat-UI chrome that isn't part of the conversation.
    public static func isChrome(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }

        let lowered = trimmed.lowercased()
        let exact: Set<String> = ["delivered", "read", "sent", "today", "yesterday", "imessage", "text message"]
        if exact.contains(lowered) { return true }

        // Pure timestamps like "3:42 PM" or "13:42".
        if let regex = Self.timestampRegex {
            let range = NSRange(location: 0, length: (trimmed as NSString).length)
            if regex.firstMatch(in: trimmed, range: range) != nil { return true }
        }
        return false
    }
}
