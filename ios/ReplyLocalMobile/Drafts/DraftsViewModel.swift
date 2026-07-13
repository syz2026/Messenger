import SwiftUI
import Observation
import ReplyLocalCore

/// Drives streamed multi-draft generation for one conversation, on whichever
/// engine the app selected at launch (Foundation Models / MLX Gemma / demo).
@MainActor
@Observable
final class DraftsViewModel {
    enum Phase: Equatable {
        case idle
        case preparing
        case generating
        case done
        case failed(String)
    }

    let conversation: ParsedConversation
    var tone: Tone
    var modifiers: Set<DraftModifier> = []
    var drafts: [Draft] = []
    var phase: Phase = .idle

    private let state: MobileAppState
    private var task: Task<Void, Never>?
    private var regenerationNonce = 0

    init(conversation: ParsedConversation, state: MobileAppState) {
        self.conversation = conversation
        self.state = state
        self.tone = state.tone
    }

    /// Kick off the first generation when the view appears.
    func startIfNeeded() {
        guard case .idle = phase else { return }
        generate()
    }

    func generate() {
        task?.cancel()
        state.cancelIdleUnload()
        task = Task { await runGeneration() }
    }

    func regenerate() {
        regenerationNonce += 1
        generate()
    }

    /// Cancel any in-flight generation. Called when leaving the Drafts screen so
    /// the on-device LLM stops promptly and a later generation can't overlap it
    /// on the shared inference container. Resets a mid-flight phase back to
    /// `.idle` so `startIfNeeded()` can restart cleanly.
    func cancel() {
        task?.cancel()
        task = nil
        if isGenerating { phase = .idle }
    }

    func setTone(_ newTone: Tone) {
        guard newTone != tone else { return }
        tone = newTone
        generate()
    }

    func toggleModifier(_ modifier: DraftModifier) {
        if modifiers.contains(modifier) {
            modifiers.remove(modifier)
        } else {
            modifiers.insert(modifier)
        }
        generate()
    }

    /// Hand-off is copy / prefilled-composer only — there is deliberately no
    /// send path (FR-14).
    func copy(_ draft: Draft) {
        state.copy(draft)
    }

    func openInMessages(_ draft: Draft) {
        state.insertInMessages(draft)
    }

    func updateText(draftID: UUID, newText: String) {
        guard let index = drafts.firstIndex(where: { $0.id == draftID }) else { return }
        drafts[index].text = newText
        drafts[index].isEdited = true
    }

    var isGenerating: Bool {
        phase == .preparing || phase == .generating
    }

    /// Shown while the compact model's one-time download may be running.
    var firstLoadNote: String? {
        guard state.needsModelDownload, isGenerating else { return nil }
        return "First generation downloads the compact model (~1 GB, one time)…"
    }

    private func runGeneration() async {
        guard !conversation.isEmpty else {
            phase = .failed("There's no message to reply to.")
            return
        }

        phase = .preparing
        drafts = []

        // Memory/perf budget per engine: FM is out-of-process (per-draft passes
        // are cheap); the in-process Gemma engine emits all drafts in ONE
        // sentinel-separated pass (see MLXReplyGenerator), so give it the
        // multi-draft token budget.
        let sampling: SamplingParameters =
            state.engine == .gemmaCompact ? .gemmaMultiDraft : .gemmaDefault
        let orderedModifiers = DraftModifier.quickModifiers.filter { modifiers.contains($0) }
        let request = DraftRequest(
            context: conversation.toConversationContext(),
            tone: tone,
            modifiers: orderedModifiers,
            count: state.draftCount,
            styleExamples: state.styleExamples,
            sampling: sampling,
            regenerationNonce: regenerationNonce
        )
        Diagnostics.log("ios generate start: tone=\(tone.rawValue) engine=\(state.engine.rawValue) count=\(request.count)")

        var working: [Int: Draft] = [:]
        do {
            for try await event in state.generator.generate(request) {
                // A cancelled consumer's stream ends normally (returns nil, no
                // throw) — never let a superseded task overwrite the state the
                // replacement generation just set.
                guard !Task.isCancelled else { return }
                switch event {
                case .draftStarted(let index, let draftTone):
                    working[index] = Draft(text: "", tone: draftTone)
                case .token(let index, let text):
                    working[index]?.text += text
                case .draftFinished(let index, let fullText):
                    if let existing = working[index] {
                        working[index] = Draft(id: existing.id, text: fullText, tone: existing.tone)
                    }
                case .allFinished:
                    break
                }
                if phase == .preparing { phase = .generating }
                publish(working)
            }
            guard !Task.isCancelled else { return }
            publish(working, final: true)
            phase = .done
            state.markModelPrepared()
            state.scheduleIdleUnload()
            Diagnostics.log("ios generate done: drafts=\(drafts.count)")
        } catch is CancellationError {
            // Superseded task: the replacement owns the state now.
        } catch {
            guard !Task.isCancelled else { return }
            phase = .failed(error.localizedDescription)
            Diagnostics.log("ios generate error: \(error.localizedDescription)")
        }
    }

    /// Map streamed drafts onto the published array keeping ids stable by index
    /// so SwiftUI animates cards in place (FR-11). Empty leftovers are trimmed
    /// only at the end.
    private func publish(_ working: [Int: Draft], final: Bool = false) {
        var ordered = working.keys.sorted().compactMap { working[$0] }
        if final {
            ordered.removeAll { $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
        drafts = ordered
    }
}
