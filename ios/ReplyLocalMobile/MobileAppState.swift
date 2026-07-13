import Foundation
import Metal
import SwiftUI
import PhotosUI
import ImageIO
import UniformTypeIdentifiers
import ReplyLocalCore
#if canImport(FoundationModels)
import ReplyLocalFM
#endif

/// Central state for the iOS app. iOS sandboxing forbids reading chat.db, so
/// input arrives by paste/typing, a conversation screenshot (on-device OCR),
/// the share extension, or the replylocal:// URL scheme.
///
/// Engine ladder (memory-first):
/// 1. Apple Foundation Models — system model out-of-process; app stays UI-size.
/// 2. MLX Gemma 3 1B compact — for iPhones without Apple Intelligence; in-process
///    with jetsam-aware preflight, single-pass multi-draft generation, unloaded
///    on backgrounding and after idle.
/// 3. Demo generator — only where neither engine exists (e.g. Simulator w/o AI).
@MainActor
final class MobileAppState: ObservableObject {
    enum Engine: String {
        case appleIntelligence   // Foundation Models (out-of-process, ~0 app memory)
        case gemmaCompact        // MLX Gemma 3 1B QAT 4-bit (in-process, older phones)
        case demo                // MockReplyGenerator
    }

    // Navigation (also driven by share-extension / URL intake)
    @Published var path: [MobileRoute] = []

    // Home input
    @Published var inputText = ""
    @Published var isProcessingImage = false
    @Published var errorMessage: String?

    // Hand-off feedback
    @Published var statusMessage: String?

    // Preferences (local-only, UserDefaults; no account, no sync)
    @Published var tone: Tone { didSet { UserDefaults.standard.set(tone.rawValue, forKey: Keys.tone) } }
    @Published var draftCount: Int { didSet { UserDefaults.standard.set(draftCount, forKey: Keys.draftCount) } }
    @Published var styleExamples: [String] { didSet { UserDefaults.standard.set(styleExamples, forKey: Keys.styleExamples) } }
    @Published var hasCompletedOnboarding: Bool { didSet { UserDefaults.standard.set(hasCompletedOnboarding, forKey: Keys.onboarding) } }
    /// True once the in-process model finished a load (weights are on disk), so
    /// the "first generation downloads ~1 GB" notice only shows when relevant.
    @Published private(set) var modelPrepared: Bool {
        didSet { UserDefaults.standard.set(modelPrepared, forKey: Keys.modelPrepared) }
    }

    /// Which engine drives drafting on this device (fixed at launch).
    let engine: Engine
    /// User-facing reason when the system model is unavailable (banner text).
    let modelUnavailableReason: String?

    /// True when a real on-device model generates drafts (FM or Gemma).
    var usingRealModel: Bool { engine != .demo }

    /// The compact-model banner/onboarding step only applies to the MLX engine.
    var needsModelDownload: Bool { engine == .gemmaCompact && !modelPrepared }

    let generator: ReplyGenerator
    private let extractor = ScreenshotTextExtractor()
    private let parser = ConversationParser()
    private var idleUnloadTask: Task<Void, Never>?

    enum Keys {
        static let tone = "defaultTone"
        static let draftCount = "draftCount"
        static let styleExamples = "styleExamples"
        static let onboarding = "hasCompletedOnboarding"
        static let modelPrepared = "modelPreparedOnce"
    }

    init() {
        let defaults = UserDefaults.standard
        self.tone = defaults.string(forKey: Keys.tone).flatMap(Tone.init(rawValue:)) ?? .warm
        let storedCount = defaults.integer(forKey: Keys.draftCount)
        self.draftCount = storedCount == 0 ? 3 : min(4, max(2, storedCount))
        self.styleExamples = defaults.stringArray(forKey: Keys.styleExamples) ?? []
        self.hasCompletedOnboarding = defaults.bool(forKey: Keys.onboarding)
        self.modelPrepared = defaults.bool(forKey: Keys.modelPrepared)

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
           path.isEmpty {
            ShareInbox.write(test)
        }
        if let shared = ShareInbox.consume() {
            receive(text: shared)
        }
    }

    /// Handles replylocal://draft hand-offs:
    /// - inline text for short payloads
    /// - tokenized clipboard/inbox intent for long payloads
    func handle(url: URL) {
        switch SharedTextHandoff.intent(from: url) {
        case .inlineText(let text):
            // Explicit payload wins: drop any stale inbox entry so a later
            // .task/scenePhase checkInbox can't push a second, competing screen.
            _ = ShareInbox.consume()
            receive(text: text)
        case .clipboardPayload(let token):
            if let shared = ShareInbox.consume(expectedToken: token) {
                receive(text: shared)
                return
            }
            if let clipboard = matchingClipboardText(for: token) {
                receive(text: clipboard)
                return
            }
            errorMessage = "Shared text wasn't received automatically. Tap Paste to continue."
        case .inboxOrDefault:
            checkInbox()   // bare replylocal://draft -> check opportunistic inbox
        }
    }

    private func receive(text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        inputText = trimmed
        errorMessage = nil
        // Shared text goes straight to drafting; replace any stale stack so two
        // share actions in a row don't pile up screens.
        path = [.drafts(.fromIncomingText(trimmed, source: .sharedText))]
    }

    private func matchingClipboardText(for token: String) -> String? {
        guard !token.isEmpty else { return nil }
        for item in UIPasteboard.general.items {
            guard let itemToken = item[SharedTextHandoff.pasteboardTokenType] as? String,
                  itemToken == token else { continue }

            if let text = item[UTType.plainText.identifier] as? String,
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return text
            }

            if let text = item[UTType.text.identifier] as? String,
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return text
            }

            if let data = item[UTType.plainText.identifier] as? Data,
               let text = String(data: data, encoding: .utf8),
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return text
            }
        }
        return nil
    }

    // MARK: - Home input → navigation

    var canGenerateFromText: Bool {
        !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Reads the clipboard — only as an explicit user action (NFR-6).
    func pasteFromClipboard() {
        if let string = UIPasteboard.general.string, !string.isEmpty {
            inputText = string
            errorMessage = nil
        }
    }

    func generateFromText() {
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        errorMessage = nil
        push(.drafts(.fromIncomingText(trimmed)))
    }

    func startDrafts(with conversation: ParsedConversation) {
        push(.drafts(conversation))
    }

    /// Push a route, ignoring a duplicate of the same kind already on top —
    /// a fast double-tap would otherwise push two identical screens (contexts
    /// carry fresh UUIDs, so value equality can't catch this).
    private func push(_ route: MobileRoute) {
        switch (route, path.last) {
        case (.drafts, .some(.drafts)), (.review, .some(.review)):
            return
        default:
            path.append(route)
        }
    }

    /// OCR a picked screenshot on-device, then route to the review step (R4).
    func process(_ item: PhotosPickerItem?) async {
        guard let item else { return }
        isProcessingImage = true
        errorMessage = nil
        defer { isProcessingImage = false }

        do {
            guard let data = try await item.loadTransferable(type: Data.self),
                  let image = Self.downsampledImage(from: data) else {
                errorMessage = "That image couldn't be loaded."
                return
            }
            let lines = try await extractor.recognizeLines(in: image)
            let conversation = parser.parse(lines: lines)
            guard !conversation.isEmpty else {
                errorMessage = "Couldn't find any text in that screenshot. Try another image, or paste the message instead."
                return
            }
            push(.review(conversation))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Decode with a bounded size (the picker allows any photo, not just
    /// screenshots): full-resolution 48MP/HEIC images through Vision OCR can
    /// spike memory into jetsam territory. The thumbnail transform also bakes
    /// in EXIF orientation, and 4096px preserves plenty of detail for OCR.
    private static func downsampledImage(from data: Data, maxPixel: CGFloat = 4096) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cgImage)
    }

    // MARK: - Model lifecycle

    /// Explicitly download + load the in-process model (onboarding / settings).
    /// No-op for Foundation Models and the demo generator.
    func prepareModel() async throws {
        try await generator.prepare()
        markModelPrepared()
        scheduleIdleUnload()
    }

    func markModelPrepared() {
        guard engine == .gemmaCompact, !modelPrepared else { return }
        modelPrepared = true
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

    func scheduleIdleUnload() {
        guard engine == .gemmaCompact else { return }
        idleUnloadTask?.cancel()
        idleUnloadTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 120 * 1_000_000_000)   // 2 min idle
            guard let self, !Task.isCancelled else { return }
            await self.generator.unload()
            Diagnostics.log("ios unload: idle")
        }
    }

    func cancelIdleUnload() {
        idleUnloadTask?.cancel()
    }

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
                Task { @MainActor [weak self] in
                    self?.statusMessage = "Couldn't open Messages — the draft is on your clipboard."
                }
            }
        }
    }

    static func messagesURL(body: String) -> URL? {
        let allowed = CharacterSet.alphanumerics
        guard let encoded = body.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: "sms:&body=\(encoded)")
    }
}
