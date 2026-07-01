import Foundation

/// Produces reply drafts for a conversation, fully on-device (G1, NFR-1).
///
/// Abstracted so the MLX-backed generator and a mock can be swapped (PRD risk R2).
/// Generation is streamed (FR-12): events arrive as tokens are produced.
public protocol ReplyGenerator: Sendable {
    /// Streams `DraftEvent`s for `request.count` draft variants.
    func generate(_ request: DraftRequest) -> AsyncThrowingStream<DraftEvent, Error>

    /// Frees any loaded model resources (NFR-10). Default: no-op.
    func unload() async
}

public extension ReplyGenerator {
    func unload() async {}
}

public extension ReplyGenerator {
    /// Convenience that collects the stream into finished `Draft`s.
    func generateDrafts(_ request: DraftRequest) async throws -> [Draft] {
        var texts: [Int: String] = [:]
        var tones: [Int: Tone] = [:]
        for try await event in generate(request) {
            switch event {
            case .draftStarted(let index, let tone):
                tones[index] = tone
                texts[index] = ""
            case .token(let index, let text):
                texts[index, default: ""] += text
            case .draftFinished(let index, let fullText):
                texts[index] = fullText
            case .allFinished:
                break
            }
        }
        return texts.keys.sorted().map { index in
            Draft(text: texts[index] ?? "", tone: tones[index] ?? request.tone)
        }
    }
}
