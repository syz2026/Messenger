import Foundation
import ReplyLocalCore

/// Value-based navigation routes. The picked screenshot is OCR'd *before*
/// navigation, so routes only carry Hashable conversation values.
enum MobileRoute: Hashable {
    /// Confirm/correct what OCR read from a screenshot before drafting.
    case review(ParsedConversation)
    /// Streamed draft generation for a confirmed conversation.
    case drafts(ParsedConversation)
}
