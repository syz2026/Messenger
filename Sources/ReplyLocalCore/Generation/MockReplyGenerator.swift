import Foundation

/// A deterministic, on-device, network-free generator used for tests and for the
/// default build (which can't link MLX without the Metal toolchain / full Xcode).
///
/// It produces distinct, tone-differentiated drafts that acknowledge the latest
/// inbound message, and varies output with `regenerationNonce` (FR-8, FR-9, FR-11).
public struct MockReplyGenerator: ReplyGenerator {
    /// Artificial per-token delay to exercise streaming UI; set 0 in tests.
    public var tokenDelayNanos: UInt64

    public init(tokenDelayNanos: UInt64 = 6_000_000) {
        self.tokenDelayNanos = tokenDelayNanos
    }

    public func generate(_ request: DraftRequest) -> AsyncThrowingStream<DraftEvent, Error> {
        let delay = tokenDelayNanos
        return AsyncThrowingStream { continuation in
            let task = Task {
                let count = request.count   // already clamped to 1...4 in DraftRequest.init
                for index in 0..<count {
                    if Task.isCancelled { break }
                    continuation.yield(.draftStarted(index: index, tone: request.tone))
                    let text = Self.text(for: request, variant: index)
                    var built = ""
                    let words = text.split(separator: " ", omittingEmptySubsequences: false)
                    for (i, word) in words.enumerated() {
                        let chunk = i == 0 ? String(word) : " " + word
                        built += chunk
                        continuation.yield(.token(index: index, text: chunk))
                        if delay > 0 { try? await Task.sleep(nanoseconds: delay) }
                    }
                    continuation.yield(.draftFinished(index: index, fullText: built))
                }
                continuation.yield(.allFinished)
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Modulo that is always in 0..<n even for negative inputs (the public
    /// `regenerationNonce` could be negative).
    private static func wrap(_ value: Int, _ n: Int) -> Int {
        guard n > 0 else { return 0 }
        return ((value % n) + n) % n
    }

    /// Deterministic draft text. Exposed for tests.
    public static func text(for request: DraftRequest, variant: Int) -> String {
        let inbound = request.context.latestInbound?.text ?? ""
        let isQuestion = inbound.contains("?")
        let pick = variant &+ request.regenerationNonce

        let openers = openers(for: request.tone)
        let bodies = isQuestion ? answers(for: request.tone) : acknowledgements(for: request.tone)
        var text = "\(openers[wrap(pick, openers.count)]) \(bodies[wrap(pick, bodies.count)])"

        if request.modifiers.contains(.shorter) {
            text = openers[wrap(pick, openers.count)]
        }
        if request.modifiers.contains(.addEmoji) || request.tone == .funny {
            text += " \(emoji(for: request.tone))"
        }
        if request.modifiers.contains(.moreFormal) {
            text = text.replacingOccurrences(of: "Hey", with: "Hello")
                       .replacingOccurrences(of: "yeah", with: "yes")
        }
        if let language = request.targetLanguage {
            text = "[\(language)] " + text
        }
        return text
    }

    // MARK: - Tone-specific phrasing (kept distinct so tones are distinguishable)

    private static func openers(for tone: Tone) -> [String] {
        switch tone {
        case .warm: return ["Aw, thanks for reaching out!", "Hey, so good to hear from you!", "Thinking of you —"]
        case .casual: return ["Hey!", "yeah for sure", "ok cool"]
        case .professional: return ["Thanks for the note.", "Appreciate you reaching out.", "Noted, thank you."]
        case .concise: return ["Got it.", "Sure.", "On it."]
        case .funny: return ["Ha! Okay,", "Well well well,", "Plot twist:"]
        case .apologetic: return ["I'm so sorry about this.", "Apologies for the delay —", "My bad,"]
        case .firm: return ["To be clear:", "Let's keep this simple:", "Here's where I land:"]
        }
    }

    private static func answers(for tone: Tone) -> [String] {
        switch tone {
        case .warm: return ["yes, that works beautifully for me.", "absolutely, count me in.", "of course — let's do it."]
        case .casual: return ["that works for me.", "sounds good, I'm in.", "yeah let's do it."]
        case .professional: return ["that works on my end.", "I'm available then.", "that should be fine."]
        case .concise: return ["Works for me.", "Yes.", "That's fine."]
        case .funny: return ["I'm in, obviously.", "twist my arm, sure.", "you had me at hello."]
        case .apologetic: return ["yes, and sorry again for the trouble.", "that works, thanks for your patience.", "I can do that."]
        case .firm: return ["yes, that works.", "that's fine, let's confirm it.", "agreed."]
        }
    }

    private static func acknowledgements(for tone: Tone) -> [String] {
        switch tone {
        case .warm: return ["thanks so much for letting me know.", "really appreciate the update.", "glad you told me!"]
        case .casual: return ["thanks for the heads up.", "good to know!", "appreciate it."]
        case .professional: return ["thank you for the update.", "I appreciate the information.", "understood, thank you."]
        case .concise: return ["Thanks.", "Understood.", "Noted."]
        case .funny: return ["noted and filed under 'important'.", "consider me updated.", "thanks, you're the best."]
        case .apologetic: return ["thank you for understanding.", "sorry for any confusion.", "I appreciate your patience."]
        case .firm: return ["thanks — let's proceed.", "understood; moving forward.", "got it, let's go."]
        }
    }

    private static func emoji(for tone: Tone) -> String {
        switch tone {
        case .warm: return "💛"
        case .funny: return "😄"
        case .casual: return "🙂"
        default: return "👍"
        }
    }
}
