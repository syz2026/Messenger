import Foundation
import ReplyLocalCore

// Real on-device Gemma inference via MLX.
//
// Compiled only when the package is built with REPLYLOCAL_ENABLE_MLX=1, which
// requires full Xcode + the Metal toolchain (MLX compiles Metal kernels).
#if canImport(MLXLLM) && canImport(MLXLMCommon)
import MLX
import MLXLLM
import MLXLMCommon
import MLXHuggingFace
import HuggingFace
import Tokenizers

public actor MLXReplyGenerator: ReplyGenerator {
    public enum GeneratorError: Error, LocalizedError {
        case insufficientMemory(neededBytes: Int64, availableBytes: Int64)

        public var errorDescription: String? {
            switch self {
            case .insufficientMemory(let needed, let available):
                let need = ByteCountFormatter.string(fromByteCount: needed, countStyle: .memory)
                let free = ByteCountFormatter.string(fromByteCount: available, countStyle: .memory)
                return "Not enough free memory to load the model (need ~\(need), ~\(free) free). "
                    + "Close other apps (especially the iOS Simulator), or pick the Compact model in Settings."
            }
        }
    }

    private let tier: ModelTier
    nonisolated let promptBuilder: PromptBuilder
    private var container: ModelContainer?
    /// In-flight load, so concurrent generate() calls coalesce onto one load
    /// instead of each starting a separate (memory-doubling) model load.
    private var loadTask: Task<ModelContainer, Error>?
    /// Bumped by unload() so a load that finishes *after* an intervening unload
    /// discards its result instead of resurrecting a model the caller freed.
    private var loadGeneration = 0

    public init(tier: ModelTier, maxTurns: Int = 20) {
        self.tier = tier
        self.promptBuilder = PromptBuilder(maxTurns: maxTurns)
    }

    /// Loads (and downloads on first use) the Gemma weights for the tier, after a
    /// memory preflight and setting conservative MLX memory limits. Coalesces
    /// concurrent callers onto a single load.
    public func load() async throws -> ModelContainer {
        if let container { return container }
        if let loadTask { return try await loadTask.value }

        let tier = self.tier
        let startGeneration = loadGeneration
        let task = Task { () throws -> ModelContainer in
            // Cap MLX memory to reduce the chance of an OOM/jetsam kill.
            #if os(iOS)
            // Phones: keep the reusable buffer cache tiny and cap allocations well
            // below the jetsam limit (weights ~0.75 GB + activations for compact).
            MLX.Memory.cacheLimit = 16 * 1024 * 1024
            MLX.Memory.memoryLimit = Int(min(Double(SystemMemory.physicalBytes) * 0.45, 1_600_000_000))
            #else
            MLX.Memory.cacheLimit = 64 * 1024 * 1024
            MLX.Memory.memoryLimit = Int(Double(SystemMemory.physicalBytes) * 0.7)
            #endif
            try Task.checkCancellation()

            // Preflight: don't attempt a load that won't fit (which would OOM-kill).
            let needed = Int64(Double(tier.approxDownloadBytes) * 1.3)
            let available = Int64(SystemMemory.availableBytes())
            Diagnostics.log("MLX preflight: tier=\(tier.rawValue) neededMB=\(needed / 1_000_000) availMB=\(available / 1_000_000)")
            if available > 0 && available < needed {
                throw GeneratorError.insufficientMemory(neededBytes: needed, availableBytes: available)
            }

            let configuration: ModelConfiguration
            switch tier {
            case .compact:   configuration = LLMRegistry.gemma3_1B_qat_4bit
            case .efficient: configuration = LLMRegistry.gemma4_e2b_it_4bit
            case .balanced:  configuration = LLMRegistry.gemma4_e4b_it_4bit
            }
            try Task.checkCancellation()
            Diagnostics.log("MLX load: start tier=\(tier.rawValue)")
            let loaded = try await #huggingFaceLoadModelContainer(configuration: configuration)
            Diagnostics.log("MLX load: done tier=\(tier.rawValue)")
            return loaded
        }
        loadTask = task
        do {
            let loaded = try await task.value
            // If unload() ran while this load was in flight, honor it: drop the
            // result rather than resurrecting a model the caller already freed.
            guard loadGeneration == startGeneration else {
                MLX.Memory.clearCache()
                throw CancellationError()
            }
            container = loaded
            loadTask = nil
            return loaded
        } catch {
            // Only clear the in-flight marker if it's still ours; a concurrent
            // unload()/load() bumps the generation and may own a newer task.
            if loadGeneration == startGeneration {
                loadTask = nil
            }
            throw error
        }
    }

    /// Frees the loaded model and MLX buffer cache (NFR-10). Safe to call while a
    /// load() is in flight: the generation bump makes that load discard its result.
    public func unload() {
        loadGeneration &+= 1
        loadTask?.cancel()
        loadTask = nil
        guard container != nil else { return }
        container = nil
        MLX.Memory.clearCache()
        Diagnostics.log("MLX unload")
    }

    nonisolated public func generate(_ request: DraftRequest) -> AsyncThrowingStream<DraftEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try Task.checkCancellation()
                    let container = try await self.load()
                    let system = self.promptBuilder.systemPrompt(for: request)
                    let user = self.promptBuilder.userPrompt(for: request)
                    let count = request.count   // already clamped to 1...4 in DraftRequest.init
                    let parameters = GenerateParameters(
                        maxTokens: request.sampling.maxTokens,
                        temperature: request.sampling.temperature,
                        topP: request.sampling.topP,
                        topK: request.sampling.topK
                    )

                    for index in 0..<count {
                        try Task.checkCancellation()
                        continuation.yield(.draftStarted(index: index, tone: request.tone))
                        let session = ChatSession(container, instructions: system, generateParameters: parameters)
                        var full = ""
                        for try await token in session.streamResponse(to: user) {
                            full += token
                            continuation.yield(.token(index: index, text: token))
                        }
                        continuation.yield(.draftFinished(
                            index: index,
                            fullText: full.trimmingCharacters(in: .whitespacesAndNewlines)))
                    }
                    Diagnostics.log("MLX generate: produced \(count) draft(s)")
                    continuation.yield(.allFinished)
                    continuation.finish()
                } catch {
                    Diagnostics.log("MLX generate error: \(error.localizedDescription)")
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
#endif
