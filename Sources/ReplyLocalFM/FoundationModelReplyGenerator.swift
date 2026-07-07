import Foundation
import ReplyLocalCore

// Reply generation via Apple's Foundation Models framework (iOS 26 / macOS 26).
//
// The system language model runs in an OS-managed process, so the app itself
// carries no model weights, no KV cache, and no Metal buffers — app memory stays
// at UI size, there is nothing to download, and nothing to unload (NFR-10 is
// satisfied by the OS). All inference is on-device (NFR-1/NFR-2).
#if canImport(FoundationModels)
import FoundationModels

/// Why the system model can't be used right now, in user-facing terms.
@available(iOS 26.0, macOS 26.0, *)
public enum FMAvailability: Sendable, Equatable {
    case available
    case unavailable(reason: String)
}

@available(iOS 26.0, macOS 26.0, *)
public struct FoundationModelReplyGenerator: ReplyGenerator {
    public enum GeneratorError: Error, LocalizedError {
        case unavailable(String)
        case generation(String)

        public var errorDescription: String? {
            switch self {
            case .unavailable(let reason): return reason
            case .generation(let message): return message
            }
        }
    }

    // Fully qualified: FoundationModels also exports a `PromptBuilder` type.
    let promptBuilder: ReplyLocalCore.PromptBuilder

    public init(maxTurns: Int = 20) {
        self.promptBuilder = ReplyLocalCore.PromptBuilder(maxTurns: maxTurns)
    }

    /// Availability of the system on-device model, with a friendly reason when
    /// it can't be used (drives the app's demo-mode banner).
    public static func availability() -> FMAvailability {
        switch SystemLanguageModel.default.availability {
        case .available:
            return .available
        case .unavailable(let reason):
            let text: String
            switch reason {
            case .deviceNotEligible:
                text = "This device doesn't support Apple Intelligence."
            case .appleIntelligenceNotEnabled:
                text = "Apple Intelligence is turned off. Enable it in Settings > Apple Intelligence & Siri."
            case .modelNotReady:
                text = "The on-device model is still downloading. Try again in a few minutes."
            @unknown default:
                text = "The on-device model is currently unavailable."
            }
            return .unavailable(reason: text)
        }
    }

    public func generate(_ request: DraftRequest) -> AsyncThrowingStream<DraftEvent, Error> {
        let promptBuilder = self.promptBuilder
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    if case .unavailable(let reason) = Self.availability() {
                        throw GeneratorError.unavailable(reason)
                    }
                    let system = promptBuilder.systemPrompt(for: request)
                    let user = promptBuilder.userPrompt(for: request)

                    for index in 0..<request.count {
                        try Task.checkCancellation()
                        continuation.yield(.draftStarted(index: index, tone: request.tone))
                        Diagnostics.log("fm: draft \(index) start")

                        // A fresh session per draft: no retained context, and each
                        // variant gets its own sampling temperature + variation hint
                        // so regenerate / multiple drafts differ (FR-8, FR-11).
                        let session = LanguageModelSession(instructions: system)
                        let temp = Self.temperature(variant: index, nonce: request.regenerationNonce)
                        let options = GenerationOptions(
                            temperature: temp,
                            maximumResponseTokens: request.sampling.maxTokens
                        )
                        let prompt = Self.variantPrompt(user, variant: index, nonce: request.regenerationNonce)

                        var previous = ""
                        do {
                            for try await snapshot in session.streamResponse(to: prompt, options: options) {
                                try Task.checkCancellation()
                                // Each snapshot carries the cumulative response text.
                                let full = snapshot.content
                                if full.hasPrefix(previous) {
                                    let delta = String(full.dropFirst(previous.count))
                                    if !delta.isEmpty {
                                        continuation.yield(.token(index: index, text: delta))
                                    }
                                }
                                // Non-prefix rewrites (rare) yield nothing mid-stream:
                                // consumers append deltas, so re-sending the full text
                                // would duplicate it. draftFinished carries the final
                                // authoritative text either way.
                                previous = full
                            }
                        } catch let error as LanguageModelSession.GenerationError {
                            throw GeneratorError.generation(Self.describe(error))
                        }
                        continuation.yield(.draftFinished(
                            index: index,
                            fullText: Self.cleaned(previous)))
                        Diagnostics.log("fm: draft \(index) done chars=\(previous.count)")
                    }
                    Diagnostics.log("fm: produced \(request.count) draft(s)")
                    continuation.yield(.allFinished)
                    continuation.finish()
                } catch {
                    Diagnostics.log("fm: error \(error.localizedDescription)")
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - Helpers

    /// Vary sampling across variants/regenerations so drafts differ.
    package static func temperature(variant: Int, nonce: Int) -> Double {
        let offsets: [Double] = [0.0, 0.25, -0.2, 0.4]
        let index = abs((variant &+ nonce) % offsets.count)   // abs of the modulo: safe for Int.min inputs
        let base = 0.9 + offsets[index]
        return min(max(base, 0.1), 1.3)
    }

    /// Nudge each variant toward a different angle without changing the task.
    package static func variantPrompt(_ user: String, variant: Int, nonce: Int) -> String {
        guard variant > 0 || nonce > 0 else { return user }
        return user + "\n\nOffer a noticeably different phrasing or angle than an earlier suggestion (variation \(variant + 1))."
    }

    /// The model occasionally wraps the reply in quotes or mimics the
    /// transcript's attribution format ("Me: ...") despite instructions.
    package static func cleaned(_ text: String) -> String {
        var result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.hasPrefix("\""), result.hasSuffix("\""), result.count >= 2 {
            result = String(result.dropFirst().dropLast())
            result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        for prefix in ["Me:", "You:", "Reply:"] where result.lowercased().hasPrefix(prefix.lowercased()) {
            result = String(result.dropFirst(prefix.count))
            break
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func describe(_ error: LanguageModelSession.GenerationError) -> String {
        switch error {
        case .guardrailViolation:
            return "Apple Intelligence declined to draft a reply for this message (safety guardrails). Try rephrasing or a different tone."
        case .exceededContextWindowSize:
            return "The conversation is too long for the on-device model. Try pasting a shorter excerpt."
        default:
            return error.localizedDescription
        }
    }
}
#endif
