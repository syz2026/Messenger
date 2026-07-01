import Foundation

public enum RecipientMatch: Sendable, Equatable {
    case match
    case mismatch(found: String)
    /// The frontmost conversation couldn't be determined (e.g. no AX title).
    case indeterminate
}

/// Verifies that the conversation a draft will be inserted into matches the one
/// the draft was generated for (FR-15), comparing the target conversation against
/// the title/identifier of the frontmost Messages conversation.
///
/// Matching is intentionally fuzzy (Messages shows contact names that may differ
/// from raw handles) and is validated at runtime per the PRD automation spike.
public struct RecipientGuard: Sendable {
    public init() {}

    public func evaluate(conversation: Conversation, frontmostTitle: String?) -> RecipientMatch {
        // Manual (pasted) conversations have no real recipient to verify against.
        if ManualContext.isManual(conversation) { return .indeterminate }

        guard let raw = frontmostTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return .indeterminate
        }

        let title = normalize(raw)
        let titleDigits = digits(raw)

        var candidates: [String] = [conversation.title, conversation.chatIdentifier]
        if let displayName = conversation.displayName { candidates.append(displayName) }
        candidates += conversation.participants.map(\.handle)
        candidates += conversation.participants.map(\.bestName)

        // Minimum lengths to avoid false-positive matches (e.g. "Jo" matching
        // "Jordan", or a single shared digit matching a phone number) — the FR-15
        // guard should err toward blocking, not approving the wrong recipient.
        let minSubstringLength = 4
        let minDigitsLength = 7

        for candidate in candidates where !candidate.isEmpty {
            let normalized = normalize(candidate)
            if !normalized.isEmpty {
                if normalized == title { return .match }
                if normalized.count >= minSubstringLength, title.count >= minSubstringLength,
                   title.contains(normalized) || normalized.contains(title) {
                    return .match
                }
            }
            let candidateDigits = digits(candidate)
            if candidateDigits.count >= minDigitsLength, titleDigits.count >= minDigitsLength,
               titleDigits.contains(candidateDigits) || candidateDigits.contains(titleDigits) {
                return .match
            }
        }
        return .mismatch(found: raw)
    }

    private func normalize(_ string: String) -> String {
        string.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }

    private func digits(_ string: String) -> String {
        string.filter { $0.isNumber }
    }
}
