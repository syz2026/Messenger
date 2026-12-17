import Foundation
import ReplyLocalCore
import llama

private enum QwenError: LocalizedError {
    case model, context, prompt, decode, noDraft

    var errorDescription: String? {
        switch self {
        case .model: "Couldn’t load the bundled Qwen model. Rebuild ReplyLocal with the verified weights."
        case .context: "Couldn’t allocate the local model. Close other apps and try again."
        case .prompt: "Try shortening the conversation or your instructions."
        case .decode: "The local model couldn’t finish this request. Try again."
        case .noDraft: "No complete replies were generated. Add a short direction and try again."
        }
    }
}

/// Actor isolation ensures that cancelled and new requests never use the same context concurrently.
public actor QwenGenerator: ReplyGenerator {
    private let url: URL?
    private var session: Session?

    public init(url: URL? = Bundle.main.url(forResource: "ReplyLocal-Qwen", withExtension: "gguf")) {
        self.url = url
    }

    public func prepare() async throws { _ = try load() }
    public func unload() async { session = nil }

    private func load() throws -> Session {
        try Task.checkCancellation()
        if let session { return session }
        guard let url else { throw QwenError.model }
        let loaded = try Session(url: url)
        session = loaded
        return loaded
    }

    public nonisolated func generate(_ request: DraftRequest) -> AsyncThrowingStream<DraftEvent, Error> {
        AsyncThrowingStream { continuation in
            let work = Task {
                do {
                    try await self.run(request, continuation)
                    continuation.yield(.allFinished)
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in work.cancel() }
        }
    }

    private func run(_ request: DraftRequest,
                     _ stream: AsyncThrowingStream<DraftEvent, Error>.Continuation) throws {
        let model = try load()
        var seen = Set<String>()
        let count = min(4, max(1, request.count))
        // One retry fills gaps after duplicate or invalid alternatives. Never emit partial replies.
        for _ in 0..<2 where seen.count < count {
            let missing = count - seen.count
            try model.complete(QwenPrompt.format(request, count: missing), count: missing, tone: request.tone) { raw in
                guard let draft = QwenPrompt.validDrafts(raw, limit: 1).first,
                      QwenPrompt.grounded(draft, for: request),
                      seen.count < count, seen.insert(QwenPrompt.key(draft)).inserted else { return }
                let index = seen.count - 1
                stream.yield(.draftStarted(index: index, tone: request.tone))
                stream.yield(.draftFinished(index: index, fullText: draft))
            }
        }
        if seen.isEmpty { throw QwenError.noDraft }
    }
}

private final class Session {
    private static let backend: Void = {
        // No backend logging of message content or performance counters.
        llama_log_set({ _, _, _ in }, nil)
        llama_backend_init()
    }()
    private let model: OpaquePointer
    private let context: OpaquePointer
    private let vocab: OpaquePointer

    init(url: URL) throws {
        _ = Self.backend
        var params = llama_model_default_params()
        params.n_gpu_layers = 99
        guard let loaded = llama_model_load_from_file(url.path, params) else { throw QwenError.model }
        var config = llama_context_default_params()
        config.n_ctx = 4096
        config.n_batch = 512
        config.n_ubatch = 256
        config.n_threads = 4
        config.n_threads_batch = 4
        config.no_perf = true
        guard let vocabulary = llama_model_get_vocab(loaded),
              let ctx = llama_init_from_model(loaded, config) else {
            llama_model_free(loaded)
            throw QwenError.context
        }
        self.context = ctx
        self.model = loaded
        self.vocab = vocabulary
    }

    deinit {
        llama_free(context)
        llama_model_free(model)
    }

    func complete(_ prompt: String, count: Int, tone: Tone, onReply: (String) -> Void) throws {
        try Task.checkCancellation()
        let capacity = Int32(prompt.utf8.count + 16)
        var tokens = [llama_token](repeating: 0, count: Int(capacity))
        let size = llama_tokenize(vocab, prompt, Int32(prompt.utf8.count), &tokens, capacity, false, true)
        let budget = ThermalGuard.cappedMaxTokens(80 * count + 32)
        guard size > 0, Int(size) + budget <= llama_n_ctx(context) else { throw QwenError.prompt }

        guard let batch = llama_batch_ext_init(context) else { throw QwenError.context }
        defer {
            llama_batch_ext_free(batch)
            // Clear both the KV cache and recurrent state, including on cancellation.
            llama_memory_clear(llama_get_memory(context), true)
        }
        var position: Int32 = 0
        func decode(_ input: ArraySlice<llama_token>) throws {
            try Task.checkCancellation()
            llama_batch_ext_clear(batch)
            for (i, token) in input.enumerated() {
                let idx = llama_batch_ext_add_token(batch, 0, token)
                guard idx >= 0, llama_batch_ext_set_pos(batch, idx, &position),
                      llama_batch_ext_set_output_logits(batch, idx, i == input.count - 1) else {
                    throw QwenError.decode
                }
                position += 1
            }
            guard llama_process(context, LLAMA_PROCESS_TYPE_DECODE, batch) == 0 else { throw QwenError.decode }
        }

        let lines = Array(repeating: "line", count: count).joined(separator: #" "\n###\n" "#)
        let rules = "root ::= " + lines + "\n" + #"line ::= [^\r\n<># \t] [^\r\n<>#]*"#
        var params = llama_sampler_chain_default_params()
        params.no_perf = true
        guard let sampler = llama_sampler_chain_init(params) else { throw QwenError.context }
        defer { llama_sampler_free(sampler) }
        guard let grammar = llama_sampler_init_grammar(vocab, rules, "root") else { throw QwenError.decode }
        llama_sampler_chain_add(sampler, grammar)
        llama_sampler_chain_add(sampler, llama_sampler_init_top_k(32))
        llama_sampler_chain_add(sampler, llama_sampler_init_penalties(llama_vocab_n_tokens(vocab), 64, 1.04, 0, 0))
        llama_sampler_chain_add(sampler, llama_sampler_init_top_p(0.92, 1))
        llama_sampler_chain_add(sampler, llama_sampler_init_temp(tone == .funny ? 0.82 : 0.68))
        llama_sampler_chain_add(sampler, llama_sampler_init_dist(UInt32.random(in: 0..<UInt32.max)))
        for start in stride(from: 0, to: Int(size), by: 512) {
            try decode(tokens[start..<min(start + 512, Int(size))])
        }
        var bytes = [UInt8]()
        var piece = [CChar](repeating: 0, count: 1024)
        let separator = Array("\n###\n".utf8)
        for _ in 0..<budget {
            try Task.checkCancellation()
            let token = llama_sampler_sample(sampler, context, -1)
            guard token >= 0 else { throw QwenError.decode }
            if llama_vocab_is_eog(vocab, token) {
                if let draft = String(bytes: bytes, encoding: .utf8) { onReply(draft) }
                return
            }
            let n = llama_token_to_piece(vocab, token, &piece, 1024, 0, false)
            guard n > 0 else { throw QwenError.decode }
            bytes.append(contentsOf: piece.prefix(Int(n)).map { UInt8(bitPattern: $0) })
            if let boundary = bytes.firstRange(of: separator) {
                if let draft = String(bytes: bytes[..<boundary.lowerBound], encoding: .utf8) { onReply(draft) }
                bytes.removeSubrange(..<boundary.upperBound)
            }
            try decode([token])
        }
    }
}
