import Foundation
import Metal
import SwiftUI
import ReplyLocalCore
#if canImport(FoundationModels)
import ReplyLocalFM
#endif

/// Central state for the iOS app. iOS sandboxing forbids reading chat.db, so the
/// pipeline is manual-context only: text arrives by paste, the share extension,
/// or the replylocal:// URL scheme.
///
/// Engine ladder (memory-first):
/// 1. Apple Foundation Models — system model out-of-process; app stays UI-size.
/// 2. MLX Gemma 3 1B compact — for iPhones without Apple Intelligence; in-process
///    (~1 GB peak) with jetsam-aware preflight, 1 draft x 120 tokens, unloaded on
///    backgrounding and after idle.
/// 3. Demo generator — only where neither engine exists (e.g. Simulator w/o AI).
@MainActor
final class MobileAppState: ObservableObject {
    enum Engine: String {
        case appleIntelligence   // Foundation Models (out-of-process, ~0 app memory)
        case gemmaCompact        // MLX Gemma 3 1B QAT 4-bit (in-process, older phones)
        case demo                // MockReplyGenerator
    }
    // Input
    @Published var inputText = ""

    // Drafting
    @Published var tone: Tone { didSet { UserDefaults.standard.set(tone.rawValue, forKey: Keys.tone) } }
    @Published var activeModifiers: Set<DraftModifier> = []
    @Published var drafts: [Draft] = []
    @Published var isGenerating = false
    @Published var generationError: String?
    @Published var statusMessage: String?

    // Settings
    @Published var styleExamples: [String] { didSet { UserDefaults.standard.set(styleExamples, forKey: Keys.styleExamples) } }

    /// Which engine drives drafting on this device (fixed at launch).
    let engine: Engine
    /// User-facing reason when the system model is unavailable (banner text).
    let modelUnavailableReason: String?

    /// True when a real on-device model generates drafts (FM or Gemma).
    var usingRealModel: Bool { engine != .demo }

    private let generator: ReplyGenerator
    private var generateTask: Task<Void, Never>?
    private var idleUnloadTask: Task<Void, Never>?
    private var regenerationNonce = 0

    enum Keys {
        static let tone = "defaultTone"
        static let styleExamples = "styleExamples"
    }

    init() {
        let defaults = UserDefaults.standard
        self.tone = defaults.string(forKey: Keys.tone).flatMap(Tone.init(rawValue:)) ?? .warm
        self.styleExamples = defaults.stringArray(forKey: Keys.styleExamples) ?? []

        // Engine ladder: FM -> MLX Gemma compact -> demo. A debug override
        // (REPLYLOCAL_FORCE_ENGINE=gemma|demo) exists for headless testing only.
        var fmReason: String? = nil
        var chosen: (Engine, ReplyGenerator)? = nil
        let forced = ProcessInfo.processInfo.environment["REPLYLOCAL_FORCE_ENGINE"]

        #if canImport(FoundationModels)
        if forced == nil {
            switch FoundationModelReplyGenerator.availability() {
            case .available:
                chosen = (.appleIntelligence, FoundationModelReplyGenerator())
            case .unavailable(let reason):
                fmReason = reason
            }
        } else {
            fmReason = "Engine override active (\(forced!))."
        }
        #else
        fmReason = "Apple Intelligence isn't supported on this device."
        #endif

        #if canImport(MLXLLM)
        if chosen == nil, forced != "demo" {
            if Self.mlxDeviceSupported {
                // Older iPhones: compact Gemma in-process. Tier is fixed — larger
                // tiers are never safe in a phone's jetsam budget.
                chosen = (.gemmaCompact, MLXReplyGenerator(tier: .compact))
            } else {
                // MLX aborts from C++ (uncatchable) without a Metal 3 GPU — e.g. the
                // Simulator or pre-A14 iPhones. Never let the ladder reach it there.
                fmReason = (fmReason ?? "Apple Intelligence is unavailable.")
                    + " This device's GPU can't run the compact model either."
            }
        }
        #endif

        let (engine, generator) = chosen ?? (.demo, MockReplyGenerator())
        self.engine = engine
        self.generator = generator
        self.modelUnavailableReason = engine == .appleIntelligence ? nil : fmReason
        Diagnostics.log("ios launch: engine=\(engine.rawValue) fmReason=\(fmReason ?? "-")")
    }

    // MARK: - Intake (share extension / URL scheme / foreground)

    /// Pulls any text the share extension dropped in the App Group inbox.
    func checkInbox() {
        // Headless-testing intake (simctl launch with SIMCTL_CHILD_…); inert in normal
        // use. Routes through the real inbox so the write->consume path is exercised.
        if let test = ProcessInfo.processInfo.environment["REPLYLOCAL_TEST_TEXT"],
           drafts.isEmpty, !isGenerating {
            ShareInbox.write(test)
        }
        if let shared = ShareInbox.consume() {
            receive(text: shared)
        }
    }

    /// Handles replylocal://draft?text=... (from the share extension or Shortcuts).
    func handle(url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return }
        let text = components.queryItems?.first { $0.name == "text" }?.value
        if let text, !text.isEmpty {
            // Explicit payload wins: drop any stale inbox entry so a later
            // .task/scenePhase checkInbox can't start a second, competing generate.
            _ = ShareInbox.consume()
            receive(text: text)
        } else {
            checkInbox()   // bare replylocal://draft -> the payload is in the inbox
        }
    }

    private func receive(text: String) {
        inputText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !inputText.isEmpty else { return }
        generate()
    }

    // MARK: - Drafting

    func toggle(_ modifier: DraftModifier) {
        if activeModifiers.contains(modifier) { activeModifiers.remove(modifier) }
        else { activeModifiers.insert(modifier) }
    }

    func generate() {
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            generationError = "Paste the message you want to reply to."
            return
        }
        // Memory/perf budget per engine: FM is out-of-process (3 drafts is cheap);
        // Gemma runs in-process on older phones, so default to a single, shorter
        // draft — Regenerate covers alternatives without tripling the KV cache.
        var sampling = SamplingParameters.gemmaDefault
        if engine == .gemmaCompact { sampling.maxTokens = 120 }
        let request = DraftRequest(
            context: ManualContext.fromPasted(trimmed),
            tone: tone,
            modifiers: Array(activeModifiers),
            count: engine == .gemmaCompact ? 1 : 3,
            styleExamples: styleExamples,
            sampling: sampling,
            regenerationNonce: regenerationNonce
        )

        generateTask?.cancel()
        idleUnloadTask?.cancel()
        drafts = []
        generationError = nil
        statusMessage = nil
        isGenerating = true
        if engine == .gemmaCompact, !modelLoadedOnce {
            statusMessage = "First generation downloads the compact model (~1 GB, one time)…"
        }
        Diagnostics.log("ios generate start: tone=\(tone.rawValue) engine=\(engine.rawValue)")

        let gen = generator
        generateTask = Task { [weak self] in
            guard let self else { return }
            var working: [Int: Draft] = [:]
            do {
                for try await event in gen.generate(request) {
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
                    // A cancelled consumer's stream ends normally (returns nil, no
                    // throw) — never let a superseded task overwrite the state the
                    // replacement generation just set.
                    guard !Task.isCancelled else { return }
                    self.drafts = working.keys.sorted().compactMap { working[$0] }
                }
                guard !Task.isCancelled else { return }
                self.isGenerating = false
                self.modelLoadedOnce = true
                if self.statusMessage?.hasPrefix("First generation") == true { self.statusMessage = nil }
                Diagnostics.log("ios generate done: drafts=\(self.drafts.count)")
                self.scheduleIdleUnload()
            } catch is CancellationError {
                // Superseded task: the replacement owns the state now.
            } catch {
                guard !Task.isCancelled else { return }
                self.generationError = error.localizedDescription
                self.isGenerating = false
                Diagnostics.log("ios generate error: \(error.localizedDescription)")
            }
        }
    }

    private var modelLoadedOnce = false

    /// MLX requires a real Metal-3 GPU (A14+/M-family). The Simulator's Metal stack
    /// (and very old devices) fail INSIDE MLX's C++ with an uncatchable abort, so
    /// this must be decided up-front rather than caught at load time.
    nonisolated static var mlxDeviceSupported: Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        return MTLCreateSystemDefaultDevice()?.supportsFamily(.metal3) ?? false
        #endif
    }

    /// Frees the in-process model when the app leaves the foreground or sits idle,
    /// so a backgrounded ReplyLocal never holds ~1 GB (Gemma engine only; a no-op
    /// for Foundation Models and the demo generator).
    func unloadForBackground() {
        guard engine == .gemmaCompact else { return }
        idleUnloadTask?.cancel()
        let gen = generator
        Task.detached { await gen.unload() }
        Diagnostics.log("ios unload: backgrounded")
    }

    private func scheduleIdleUnload() {
        guard engine == .gemmaCompact else { return }
        idleUnloadTask?.cancel()
        idleUnloadTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 120 * 1_000_000_000)   // 2 min idle
            guard let self, !Task.isCancelled, !self.isGenerating else { return }
            await self.generator.unload()
            Diagnostics.log("ios unload: idle")
        }
    }

    func regenerate() {
        regenerationNonce += 1
        generate()
    }

    func updateDraftText(_ id: UUID, to text: String) {
        guard let index = drafts.firstIndex(where: { $0.id == id }) else { return }
        let original = drafts[index]
        drafts[index] = Draft(id: original.id, text: text, tone: original.tone)
    }

    // MARK: - Hand-off (iOS: copy, or Messages composer pre-filled via sms:)

    func copy(_ draft: Draft) {
        UIPasteboard.general.string = draft.text
        statusMessage = "Copied — paste it into your Messages conversation."
    }

    /// Opens Messages with the draft pre-filled in a new-message composer
    /// (`sms:&body=`). iOS offers no API to fill an existing thread's compose
    /// field; for replies inside a thread, Copy is the path.
    func insertInMessages(_ draft: Draft) {
        guard let url = Self.messagesURL(body: draft.text) else {
            copy(draft)
            return
        }
        UIPasteboard.general.string = draft.text   // belt & braces: also on clipboard
        UIApplication.shared.open(url) { [weak self] opened in
            if !opened {
                self?.statusMessage = "Couldn't open Messages — the draft is on your clipboard."
            }
        }
    }

    static func messagesURL(body: String) -> URL? {
        let allowed = CharacterSet.alphanumerics
        guard let encoded = body.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: "sms:&body=\(encoded)")
    }
}
