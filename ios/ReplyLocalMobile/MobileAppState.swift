import Foundation
import SwiftUI
import ReplyLocalCore
#if canImport(FoundationModels)
import ReplyLocalFM
#endif

/// Central state for the iOS app. iOS sandboxing forbids reading chat.db, so the
/// pipeline is manual-context only: text arrives by paste, the share extension,
/// or the replylocal:// URL scheme; drafts stream from the system on-device model
/// (Apple Foundation Models). The app process never loads model weights, so its
/// memory stays at UI size (NFR-10 by construction).
@MainActor
final class MobileAppState: ObservableObject {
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

    /// True when the system on-device model is generating (vs. the demo mock).
    let usingRealModel: Bool
    /// User-facing reason when the system model is unavailable (demo banner).
    let modelUnavailableReason: String?

    private let generator: ReplyGenerator
    private var generateTask: Task<Void, Never>?
    private var regenerationNonce = 0

    enum Keys {
        static let tone = "defaultTone"
        static let styleExamples = "styleExamples"
    }

    init() {
        let defaults = UserDefaults.standard
        self.tone = defaults.string(forKey: Keys.tone).flatMap(Tone.init(rawValue:)) ?? .warm
        self.styleExamples = defaults.stringArray(forKey: Keys.styleExamples) ?? []

        #if canImport(FoundationModels)
        switch FoundationModelReplyGenerator.availability() {
        case .available:
            self.generator = FoundationModelReplyGenerator()
            self.usingRealModel = true
            self.modelUnavailableReason = nil
        case .unavailable(let reason):
            self.generator = MockReplyGenerator()
            self.usingRealModel = false
            self.modelUnavailableReason = reason
        }
        #else
        self.generator = MockReplyGenerator()
        self.usingRealModel = false
        self.modelUnavailableReason = "Foundation Models framework unavailable in this build."
        #endif
        Diagnostics.log("ios launch: realModel=\(usingRealModel) reason=\(modelUnavailableReason ?? "-")")
    }

    // MARK: - Intake (share extension / URL scheme / foreground)

    /// Pulls any text the share extension dropped in the App Group inbox.
    func checkInbox() {
        if let shared = ShareInbox.consume() {
            receive(text: shared)
        }
    }

    /// Handles replylocal://draft?text=... (from the share extension or Shortcuts).
    func handle(url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return }
        let text = components.queryItems?.first { $0.name == "text" }?.value
        if let text, !text.isEmpty {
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
        let request = DraftRequest(
            context: ManualContext.fromPasted(trimmed),
            tone: tone,
            modifiers: Array(activeModifiers),
            count: 3,
            styleExamples: styleExamples,
            regenerationNonce: regenerationNonce
        )

        generateTask?.cancel()
        drafts = []
        generationError = nil
        statusMessage = nil
        isGenerating = true
        Diagnostics.log("ios generate start: tone=\(tone.rawValue) real=\(usingRealModel)")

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
                    self.drafts = working.keys.sorted().compactMap { working[$0] }
                }
                self.isGenerating = false
                Diagnostics.log("ios generate done: drafts=\(self.drafts.count)")
            } catch is CancellationError {
                self.isGenerating = false
            } catch {
                self.generationError = error.localizedDescription
                self.isGenerating = false
                Diagnostics.log("ios generate error: \(error.localizedDescription)")
            }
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
