#if QWEN_ENABLED
import Foundation
import ReplyLocalCore

/// Exercise the packaged app without launching windows, a Messages read or handoff.
@main
enum ReplyLocalLaunch {
    @MainActor static func main() async {
        guard CommandLine.arguments.dropFirst().first == "--check-model" else {
            ReplyLocalApp.main()
            return
        }
        do {
            try await checkModel()
        } catch {
            print("Model check failed. \(error.localizedDescription)")
            exit(1)
        }
    }

    @MainActor private static func checkModel() async throws {
        let state = AppState(checkingModel: true)
        guard state.usingRealModel, !state.isGenerateBlockedByMissingModel else {
            throw CheckFailure.missingModel
        }
        state.usingManualInput = true
        state.manualInputText = "Should we meet on Tuesday?"
        state.replyIntent = "Decline Tuesday and suggest Thursday."
        state.generate()
        // Simulate switching conversations mid-request. The old task must never insert anything.
        state.manualInputText = "Can we meet on Tuesday?"
        guard state.replyIntent.isEmpty, state.drafts.isEmpty, !state.isGenerating else {
            throw CheckFailure.staleContext
        }
        state.replyIntent = "Decline Tuesday and suggest Thursday."
        for message in ["Can we meet on Tuesday?", "¡Ya llegué a casa!"] {
            state.manualInputText = message
            state.generate()
            await state.waitForDrafts()
            if let error = state.generationError {
                throw NSError(domain: "ReplyLocal", code: 1, userInfo: [NSLocalizedDescriptionKey: error])
            }
            let drafts = state.drafts
            guard !drafts.isEmpty, drafts.count <= state.draftCount, !state.isGenerating,
                  Set(drafts.map { QwenPrompt.key($0.text) }).count == drafts.count,
                  drafts.allSatisfy({ !$0.text.isEmpty && !$0.text.contains("###") && !$0.text.contains("<") }) else {
                throw CheckFailure.output
            }
            for draft in drafts { print(draft.text) }
        }
    }

    enum CheckFailure: LocalizedError {
        case missingModel, staleContext, output
        var errorDescription: String? {
            switch self {
            case .missingModel: "No bundled Qwen model was found."
            case .staleContext: "The previous conversation was not cleared."
            case .output: "The generated drafts did not pass the format checks."
            }
        }
    }
}
#endif
