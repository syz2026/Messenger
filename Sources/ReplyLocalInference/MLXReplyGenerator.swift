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
    private let storage: ModelStorage
    private var container: ModelContainer?
    /// In-flight load, so concurrent generate() calls coalesce onto one load
    /// instead of each starting a separate (memory-doubling) model load.
    private var loadTask: Task<ModelContainer, Error>?
    /// Bumped by unload() so a load that finishes *after* an intervening unload
    /// discards its result instead of resurrecting a model the caller freed.
    private var loadGeneration = 0
    /// True from the moment an unload() starts until it has fully cancelled +
    /// awaited any in-flight load and cleared container/cache. While true,
    /// load() (and any second, concurrent unload()) must not read/mutate
    /// `container`/`loadTask` — those callers park on `unloadWaiters` instead,
    /// so nobody can attach to (or restart) a load the unload is mid-tearing-down.
    private var isUnloading = false
    private var unloadWaiters: [CheckedContinuation<Void, Never>] = []

    public init(tier: ModelTier, maxTurns: Int = 20, storage: ModelStorage = ModelStorage()) {
        self.tier = tier
        self.promptBuilder = PromptBuilder(maxTurns: maxTurns)
        self.storage = storage
    }

    /// Loads (and downloads on first use) the Gemma weights for the tier, after a
    /// memory preflight and setting conservative MLX memory limits. Coalesces
    /// concurrent callers onto a single load.
    public func load() async throws -> ModelContainer {
        // An unload() in progress owns `container`/`loadTask` until it finishes
        // tearing down; wait for it rather than racing it — otherwise we could
        // coalesce onto the very load task unload() is cancelling, or resurrect
        // `container` between unload() clearing it and it clearing `isUnloading`.
        //
        // `while`, not `if`: `resumeUnloadWaiters()` wakes every parked waiter,
        // but actor reentrancy means a brand-new `unload()` call can be
        // scheduled and grab `isUnloading` again before a just-woken waiter
        // actually gets to run past this check. A single `if` would let that
        // waiter fall through believing the (now-stale) unload it originally
        // waited for is done, and touch `container`/`loadTask` while the
        // *second* unload still owns them. Looping re-checks `isUnloading`
        // every time we wake up, parking again on whichever unload is current.
        while isUnloading {
            await waitForUnload()
            try Task.checkCancellation()
        }
        if let container { return container }
        if let loadTask {
            // Capture the generation *before* coalescing onto the existing
            // task. If unload() runs while we're waiting — bumping the
            // generation (and, per its own contract, awaiting this very
            // task before it returns) — a stale/racing success here must not
            // resurrect the container the caller already asked to free; only
            // the original owner (below) resurrects it, and only if the
            // generation still matches.
            let waitGeneration = loadGeneration
            let loaded = try await loadTask.value
            guard loadGeneration == waitGeneration else {
                throw CancellationError()
            }
            return loaded
        }

        let tier = self.tier
        let storage = self.storage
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
            if let localDir = storage.usableSnapshotDirectory(for: tier) {
                // App-managed snapshot already verified on disk (Settings downloader):
                // load directly, no HF cache duplication or network access.
                configuration = ModelConfiguration(directory: localDir)
                Diagnostics.log("MLX load: local snapshot \(tier.rawValue)")
            } else {
                switch tier {
                case .compact:   configuration = LLMRegistry.gemma3_1B_qat_4bit
                case .efficient: configuration = LLMRegistry.gemma4_e2b_it_4bit
                case .balanced:  configuration = LLMRegistry.gemma4_e4b_it_4bit
                }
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
            // Don't clear the (process-global) MLX cache here: unload() already
            // awaits this very task before it clears the cache itself, which is
            // what guarantees the clear happens strictly before any fresh
            // post-unload load can start. This continuation can resume late
            // (after unload() has already finished and a new load began); a
            // clearCache() call here would race that new load's allocations.
            guard loadGeneration == startGeneration else {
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

    /// Explicit "prepare the model" hook (onboarding / settings): downloads and
    /// loads the tier's weights so the first generation doesn't stall.
    public func prepare() async throws {
        _ = try await load()
    }

    /// Frees the loaded model and MLX buffer cache (NFR-10), acting as a full
    /// barrier: by the time this returns, any load() that was in flight has
    /// completely finished running (cancelled or not) and `container` is nil —
    /// safe for a caller to then delete the weight files on disk. Safe to call
    /// while a load() is in flight, and safe to call concurrently with itself
    /// (a second caller just waits for the first to finish; it does no work).
    public func unload() async {
        // A second caller (or `load()`, above) arriving while this actor is
        // mid-unload parks here instead of touching `container`/`loadTask`,
        // which the in-progress unload still owns until it clears `isUnloading`.
        //
        // `while`, not `if`: mirrors `load()`'s loop above, for the same
        // reason — a woken waiter must re-check whether a *different* unload
        // has since claimed `isUnloading` before trusting that the unload it
        // was waiting for is what actually finished. `didWait` preserves the
        // original "only the very first caller does the real teardown; every
        // caller that had to wait at all just returns once fully unblocked"
        // contract — by the time `isUnloading` reads false, the unloader that
        // just finished (whichever one it was) has already guaranteed
        // `container`/`loadTask` are nil, so a waiter doesn't need to redo
        // that work itself. `unload()` is a non-throwing barrier by contract,
        // so unlike `load()` there is no cancellation check between iterations.
        var didWait = false
        while isUnloading {
            didWait = true
            await waitForUnload()
        }
        if didWait { return }
        isUnloading = true
        loadGeneration &+= 1
        let capturedLoadTask = loadTask
        let hadLoadTask = capturedLoadTask != nil
        capturedLoadTask?.cancel()
        if let capturedLoadTask {
            // Wait for the cancelled load to actually stop running — it may
            // still be mid-read of the weight files on disk — before we clear
            // state and let the caller unlink/replace them.
            _ = try? await capturedLoadTask.value
        }
        // `load()`'s own completion may have already cleared this if it woke
        // up first and saw a stale generation; clearing it again here is safe.
        loadTask = nil
        let hadContainer = container != nil
        if hadContainer {
            container = nil
        }
        if hadContainer || hadLoadTask {
            MLX.Memory.clearCache()
            Diagnostics.log("MLX unload")
        }
        isUnloading = false
        resumeUnloadWaiters()
    }

    /// Parks the caller until the in-progress unload() finishes. No-op if none
    /// is in progress (checked by callers before invoking this).
    private func waitForUnload() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            unloadWaiters.append(continuation)
        }
    }

    /// Wakes every load()/unload() call parked on the unload that just
    /// finished. Must run synchronously with (no `await` between) the state
    /// clears above so no newly-arriving call can observe a half-finalized
    /// unload — actor isolation means nothing else can run in between.
    private func resumeUnloadWaiters() {
        let waiters = unloadWaiters
        unloadWaiters = []
        for waiter in waiters {
            waiter.resume()
        }
    }

    nonisolated public func generate(_ request: DraftRequest) -> AsyncThrowingStream<DraftEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try Task.checkCancellation()
                    let container = try await self.load()
                    if request.count > 1 {
                        // One pass emits all drafts, sentinel-separated (the iOS
                        // MVP's approach) — ~N× faster than one pass per draft.
                        try await Self.generateMultiDraft(
                            request, container: container,
                            promptBuilder: self.promptBuilder, continuation: continuation)
                    } else {
                        try await Self.generateSingleDraft(
                            request, container: container,
                            promptBuilder: self.promptBuilder, continuation: continuation)
                    }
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

    // MARK: - Generation strategies

    private static func makeParameters(_ sampling: SamplingParameters) -> GenerateParameters {
        var parameters = GenerateParameters(
            maxTokens: sampling.maxTokens,
            temperature: sampling.temperature,
            topP: sampling.topP,
            topK: sampling.topK
        )
        if let penalty = sampling.repetitionPenalty {
            parameters.repetitionPenalty = penalty
        }
        return parameters
    }

    private static func generateSingleDraft(
        _ request: DraftRequest,
        container: ModelContainer,
        promptBuilder: PromptBuilder,
        continuation: AsyncThrowingStream<DraftEvent, Error>.Continuation
    ) async throws {
        let system = promptBuilder.systemPrompt(for: request)
        let user = promptBuilder.userPrompt(for: request)
        var sampling = request.sampling.adjusted(for: request.tone)
        sampling.maxTokens = ThermalGuard.cappedMaxTokens(sampling.maxTokens)

        try Task.checkCancellation()
        continuation.yield(.draftStarted(index: 0, tone: request.tone))
        let session = ChatSession(container, instructions: system, generateParameters: makeParameters(sampling))
        var full = ""
        for try await token in session.streamResponse(to: user) {
            full += token
            continuation.yield(.token(index: 0, text: token))
        }
        continuation.yield(.draftFinished(
            index: 0,
            fullText: full.trimmingCharacters(in: .whitespacesAndNewlines)))
        Diagnostics.log("MLX generate: produced 1 draft")
    }

    /// Streams one generation and splits it into `request.count` drafts with
    /// `DraftStreamParser`, which does the expensive full re-split/clean/dedupe
    /// pass (via `DraftParser`) only when a token introduces a new line —
    /// not on every one of up to 320 streamed tokens (audit F3). Because the
    /// parser cleans text (markers/quotes/dedupe), earlier segments can
    /// change retroactively; mid-stream we only emit clean prefix deltas, and
    /// every index gets an authoritative `draftFinished(fullText:)` at the
    /// end (consumers replace text on it).
    private static func generateMultiDraft(
        _ request: DraftRequest,
        container: ModelContainer,
        promptBuilder: PromptBuilder,
        continuation: AsyncThrowingStream<DraftEvent, Error>.Continuation
    ) async throws {
        let system = promptBuilder.multiDraftSystemPrompt(for: request)
        let user = promptBuilder.multiDraftUserPrompt(for: request)
        var sampling = request.sampling.adjusted(for: request.tone)
        // A per-draft budget (e.g. the 200-token default) can't fit 2-4 drafts
        // in one pass; raise to the multi-draft budget, then apply the thermal cap.
        sampling.maxTokens = ThermalGuard.cappedMaxTokens(
            max(sampling.maxTokens, SamplingParameters.gemmaMultiDraft.maxTokens))
        if sampling.repetitionPenalty == nil {
            sampling.repetitionPenalty = SamplingParameters.gemmaMultiDraft.repetitionPenalty
        }

        var parser = DraftStreamParser(maxDrafts: request.count)
        let session = ChatSession(container, instructions: system, generateParameters: makeParameters(sampling))

        var finishedIndices = Set<Int>()
        var nonEmptyFinishedIndices = Set<Int>()
        func emit(_ events: [DraftStreamParser.Event]) {
            for event in events {
                switch event {
                case .started(let index):
                    continuation.yield(.draftStarted(index: index, tone: request.tone))
                case .delta(let index, let text):
                    continuation.yield(.token(index: index, text: text))
                case .finished(let index, let fullText):
                    finishedIndices.insert(index)
                    if !fullText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        nonEmptyFinishedIndices.insert(index)
                    }
                    continuation.yield(.draftFinished(index: index, fullText: fullText))
                }
            }
        }

        for try await token in session.streamResponse(to: user) {
            try Task.checkCancellation()
            emit(parser.ingest(token))
        }
        emit(parser.finish())
        Diagnostics.log("MLX generate: produced \(nonEmptyFinishedIndices.count) draft(s) in one pass (asked \(request.count), finished \(finishedIndices.count))")
    }
}
#endif
