import Foundation
import Combine
import AppKit
import ReplyLocalCore
#if MLX_ENABLED
import ReplyLocalInference
#endif

/// Central app state wiring the ingestion, generation, and hand-off services
/// together for the UI. All message-content work stays on-device (NFR-1).
@MainActor
final class AppState: ObservableObject {
    // Services
    let permissions = PermissionsManager()
    let modelManager = ModelManager()
    private var generator: ReplyGenerator
    private let handoff: DraftHandoff
    private let guardian = RecipientGuard()
    private var messageStore: MessageStore?
    private var hotkeyInstalled = false
    #if MLX_ENABLED
    private var generatorTier: ModelTier?
    #endif

    // Permissions
    @Published var fdaStatus: PermissionStatus = .unknown

    // Conversations
    @Published var conversations: [Conversation] = []
    @Published var selectedConversationID: Int64?
    /// True while the (off-main-thread) chat.db read is in flight, so the UI can
    /// show a spinner instead of appearing frozen.
    @Published var isLoadingConversations = false

    // Manual fallback (FR-7)
    @Published var usingManualInput = false
    @Published var manualInputText = ""

    // Drafting
    @Published var tone: Tone { didSet { UserDefaults.standard.set(tone.rawValue, forKey: Keys.tone) } }
    @Published var activeModifiers: Set<DraftModifier> = []
    @Published var translateLanguage = ""
    @Published var drafts: [Draft] = []
    @Published var isGenerating = false
    @Published var generationError: String?
    @Published var statusMessage: String?

    // Settings
    @Published var contextDepth: Int { didSet { UserDefaults.standard.set(contextDepth, forKey: Keys.contextDepth) } }
    @Published var styleExamples: [String] { didSet { UserDefaults.standard.set(styleExamples, forKey: Keys.styleExamples) } }

    // Onboarding
    @Published var showOnboarding: Bool

    private var regenerationNonce = 0
    private var generateTask: Task<Void, Never>?
    private var idleUnloadTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    /// When set (e.g. by the global hotkey), the top draft is auto-inserted into
    /// Messages once generation finishes. Never auto-sends (FR-16).
    private var autoInsertAfterGenerate = false

    enum Keys {
        static let tone = "defaultTone"
        static let contextDepth = "contextDepth"
        static let styleExamples = "styleExamples"
        static let onboarded = "didCompleteOnboarding"
    }

    init() {
        let defaults = UserDefaults.standard
        self.tone = defaults.string(forKey: Keys.tone).flatMap(Tone.init(rawValue:)) ?? .warm
        let depth = defaults.integer(forKey: Keys.contextDepth)
        self.contextDepth = depth == 0 ? 20 : depth
        self.styleExamples = defaults.stringArray(forKey: Keys.styleExamples) ?? []
        self.showOnboarding = !defaults.bool(forKey: Keys.onboarded)

        self.handoff = AccessibilityInserter()
        #if MLX_ENABLED
        self.generator = MLXReplyGenerator(tier: modelManager.selectedTier)
        self.generatorTier = modelManager.selectedTier
        #else
        self.generator = MockReplyGenerator()
        #endif
    }

    /// Returns the generator for the currently-selected tier, rebuilding it if the
    /// user switched tiers (otherwise a tier change would have no effect until the
    /// app restarts).
    private func currentGenerator() -> ReplyGenerator {
        #if MLX_ENABLED
        if generatorTier != modelManager.selectedTier {
            let previous = generator
            // Wait for any in-flight (already-cancelled) generation to finish
            // draining before freeing the old model's MLX buffers, so we never
            // clear the cache while a stream is still evaluating.
            let pending = generateTask
            Task {
                _ = await pending?.value
                await previous.unload()
            }
            generator = MLXReplyGenerator(tier: modelManager.selectedTier)
            generatorTier = modelManager.selectedTier
        }
        #endif
        return generator
    }

    /// True when real on-device Gemma inference is compiled in (full Xcode build).
    var usingRealModel: Bool {
        #if MLX_ENABLED
        true
        #else
        false
        #endif
    }

    // MARK: - Conversations

    /// Refreshes permissions + the conversation list. The chat.db work — opening the
    /// DB, the recent-conversations query, and (on a locked live DB) copying a
    /// possibly multi-GB snapshot — runs OFF the main thread. Doing it on @MainActor
    /// froze the UI into a watchdog beachball on large Messages databases, which
    /// presents as a "crash" right after Full Disk Access is granted. Fire-and-forget.
    func refresh() {
        // Coalesce: onAppear + didBecomeActive (and the toolbar button) can all fire
        // in quick succession; without this they'd stack concurrent chat.db loads.
        guard refreshTask == nil else { return }
        refreshTask = Task { [weak self] in
            await self?.refreshConversations()
            self?.refreshTask = nil
        }
    }

    /// Awaitable refresh so callers that need the loaded list (the hotkey flow) can
    /// wait for it rather than racing an empty `conversations`.
    func refreshConversations() async {
        fdaStatus = permissions.fullDiskAccessStatus()

        guard fdaStatus == .granted else {
            messageStore = nil
            conversations = []
            usingManualInput = true
            isLoadingConversations = false
            return
        }

        isLoadingConversations = true
        // Heavy chat.db I/O off the main thread. ChatDBMessageStore is Sendable.
        // Reuse an already-open store so repeated focus refreshes don't re-open (and
        // potentially re-copy a multi-GB snapshot of) the live database every time.
        let existing = messageStore
        let loaded: (MessageStore, [Conversation])? = await Task.detached(priority: .userInitiated) {
            do {
                let store: MessageStore
                if let existing {
                    store = existing
                } else {
                    Diagnostics.log("chatdb: open start")
                    store = try ChatDBMessageStore()
                    Diagnostics.log("chatdb: open ok")
                }
                Diagnostics.log("chatdb: querying")
                let convos = try store.recentConversations(limit: 40)
                Diagnostics.log("chatdb: query ok count=\(convos.count)")
                return (store, convos)
            } catch {
                Diagnostics.log("chatdb: failed \(error.localizedDescription)")
                return nil
            }
        }.value

        isLoadingConversations = false
        if let (store, convos) = loaded {
            messageStore = store
            conversations = convos
            usingManualInput = convos.isEmpty
            if selectedConversationID == nil || !conversations.contains(where: { $0.id == selectedConversationID }) {
                selectedConversationID = conversations.first?.id
            }
        } else {
            messageStore = nil
            usingManualInput = true
        }
    }

    var selectedConversation: Conversation? {
        conversations.first { $0.id == selectedConversationID }
    }

    private func currentConversation() -> Conversation? {
        if usingManualInput {
            return ManualContext.fromPasted(manualInputText).conversation
        }
        return selectedConversation
    }

    // MARK: - Drafting

    func toggle(_ modifier: DraftModifier) {
        if activeModifiers.contains(modifier) { activeModifiers.remove(modifier) }
        else { activeModifiers.insert(modifier) }
    }

    private func buildModifiers() -> [DraftModifier] {
        var mods = Array(activeModifiers)
        let language = translateLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
        if !language.isEmpty { mods.append(.translate(language)) }
        return mods
    }

    func generate() {
        Diagnostics.log("generate: entered manual=\(usingManualInput) sel=\(selectedConversationID?.description ?? "nil") loading=\(isLoadingConversations)")

        // Capture inputs on the main actor; the conversation context read (a chat.db
        // query for a selected conversation) then happens OFF the main thread so a
        // large Messages database can't freeze the UI on Generate.
        let manual = usingManualInput
        let manualText = manualInputText
        let selID = selectedConversationID
        let store = messageStore
        let depth = contextDepth
        let toneValue = tone
        let mods = buildModifiers()
        let styles = styleExamples
        let language = translateLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
        let nonce = regenerationNonce
        let autoInsert = autoInsertAfterGenerate
        autoInsertAfterGenerate = false

        generateTask?.cancel()
        idleUnloadTask?.cancel()
        drafts = []
        generationError = nil
        statusMessage = nil
        isGenerating = true

        let gen = currentGenerator()
        generateTask = Task { [weak self] in
            guard let self else { return }

            // Off-main context read (DB query for a selected conversation; cheap for manual).
            let context: ConversationContext? = await Task.detached(priority: .userInitiated) { () -> ConversationContext? in
                if manual {
                    let trimmed = manualText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return nil }
                    return ManualContext.fromPasted(trimmed)
                }
                guard let selID, let store else { return nil }
                Diagnostics.log("context: querying chat \(selID) off-main (depth=\(depth))")
                let ctx = try? store.context(forChat: selID, depth: depth)
                Diagnostics.log("context: returned turns=\(ctx?.turns.count ?? -1)")
                return ctx
            }.value

            guard let context else {
                self.isGenerating = false
                self.generationError = manual ? "Paste a message to draft a reply." : "Select a conversation first."
                Diagnostics.log("generate: no context (manual=\(manual)) — aborted")
                return
            }

            let request = DraftRequest(
                context: context,
                tone: toneValue,
                modifiers: mods,
                count: 3,
                styleExamples: styles,
                targetLanguage: language.isEmpty ? nil : language,
                regenerationNonce: nonce
            )
            Diagnostics.log("generate start: tier=\(self.modelManager.selectedTier.rawValue) manual=\(manual) real=\(self.usingRealModel) turns=\(context.turns.count)")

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
                Diagnostics.log("generate done: drafts=\(self.drafts.count)")
                if autoInsert, let top = self.drafts.first {
                    self.insert(top)
                }
                self.scheduleIdleUnload()
            } catch is CancellationError {
                self.isGenerating = false
            } catch {
                self.generationError = error.localizedDescription
                self.isGenerating = false
                Diagnostics.log("generate error: \(error.localizedDescription)")
            }
        }
    }

    func regenerate() {
        regenerationNonce += 1
        generate()
    }

    /// Unloads the model after a period of inactivity to free memory (NFR-10).
    private func scheduleIdleUnload() {
        idleUnloadTask?.cancel()
        idleUnloadTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5 * 60 * 1_000_000_000)
            guard let self, !Task.isCancelled else { return }
            await self.generator.unload()
        }
    }

    func updateDraftText(_ id: UUID, to text: String) {
        guard let index = drafts.firstIndex(where: { $0.id == id }) else { return }
        let original = drafts[index]
        drafts[index] = Draft(id: original.id, text: text, tone: original.tone)
    }

    func insert(_ draft: Draft) {
        guard let conversation = currentConversation() else {
            statusMessage = "No conversation selected."
            return
        }
        Task { [weak self] in
            guard let self else { return }
            let result = await self.handoff.insert(draft.text, for: conversation)
            self.statusMessage = Self.describe(result)
        }
    }

    static func describe(_ result: HandoffResult) -> String {
        switch result {
        case .inserted:
            return "Inserted into Messages — review it, then press Return to send."
        case .copiedToClipboard:
            return "Copied to clipboard — paste into Messages with ⌘V."
        case .blockedRecipientMismatch(let expected, let found):
            return "Blocked for safety: Messages is showing “\(found)”, not “\(expected)”. Open the right conversation and try again."
        case .failed(let message):
            return message
        }
    }

    // MARK: - Global hotkey (Flow C)

    func installHotkeyIfNeeded() {
        guard !hotkeyInstalled else { return }
        hotkeyInstalled = true
        GlobalHotkey.shared.register { [weak self] in
            self?.quickDraftForFocusedConversation()
        }
    }

    /// Drafts replies for the conversation currently focused in Messages (Flow C).
    func quickDraftForFocusedConversation() {
        bringMainWindowToFront()

        guard permissions.accessibilityStatus() == .granted else {
            statusMessage = "Enable Accessibility to use the \(GlobalHotkey.displayName) hotkey."
            return
        }
        let title = MessagesApp.frontmostConversationTitle()
        Task { [weak self] in
            guard let self else { return }
            await self.refreshConversations()
            if let title,
               let match = self.conversations.first(where: { self.guardian.evaluate(conversation: $0, frontmostTitle: title) == .match }) {
                self.usingManualInput = false
                self.selectedConversationID = match.id
                self.autoInsertAfterGenerate = true   // Flow C: auto-load the top draft into Messages
                self.generate()
            } else if let title {
                self.statusMessage = "Couldn't match the focused Messages conversation (“\(title)”). Pick it from the list."
            } else {
                self.statusMessage = "Open a conversation in Messages, then press \(GlobalHotkey.displayName)."
            }
        }
    }

    func bringMainWindowToFront() {
        NSApp.activate()
        let window = NSApp.windows.first { $0.identifier?.rawValue == "main" }
            ?? NSApp.windows.first { $0.title == "ReplyLocal" }
        window?.makeKeyAndOrderFront(nil)
    }

    // MARK: - Onboarding & data

    func completeOnboarding() {
        UserDefaults.standard.set(true, forKey: Keys.onboarded)
        showOnboarding = false
        refresh()
    }

    /// Deletes all local data in one action (NFR-4): models, style examples, drafts, settings.
    func deleteAllLocalData() {
        let pending = generateTask
        generateTask?.cancel()
        isGenerating = false
        let oldGenerator = generator
        Task {
            _ = await pending?.value
            await oldGenerator.unload()
        }
        for tier in ModelTier.allCases { modelManager.remove(tier) }
        // Also remove the Hugging Face hub cache where MLX downloads the weights,
        // so a wipe truly removes the model from disk (NFR-4).
        let home = FileManager.default.homeDirectoryForCurrentUser
        for sub in [".cache/huggingface", "Documents/huggingface", "Library/Caches/huggingface"] {
            try? FileManager.default.removeItem(at: home.appendingPathComponent(sub))
        }
        styleExamples = []
        drafts = []
        manualInputText = ""
        let defaults = UserDefaults.standard
        [Keys.tone, Keys.contextDepth, Keys.styleExamples].forEach(defaults.removeObject(forKey:))
        statusMessage = "All local ReplyLocal data was deleted."
    }
}
