import Foundation
import Combine
import AppKit
import ReplyLocalCore
#if MLX_ENABLED
import ReplyLocalInference
#elseif QWEN_ENABLED
import ReplyLocalQwen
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
    private var cancellables = Set<AnyCancellable>()
    #if MLX_ENABLED
    private var generatorTier: ModelTier?
    #endif

    // Permissions
    @Published var fdaStatus: PermissionStatus = .unknown

    // Conversations
    @Published var conversations: [Conversation] = []
    @Published var selectedConversationID: Int64? {
        didSet { if oldValue != selectedConversationID { contextDidChange() } }
    }
    /// True while the (off-main-thread) chat.db read is in flight, so the UI can
    /// show a spinner instead of appearing frozen.
    @Published var isLoadingConversations = false

    // Manual fallback (FR-7)
    @Published var usingManualInput = false {
        didSet { if oldValue != usingManualInput { contextDidChange() } }
    }
    @Published var manualInputText = "" {
        didSet { if oldValue != manualInputText { contextDidChange() } }
    }
    // Intentionally in-memory only. Do not persist guidance with style preferences.
    @Published var replyIntent = ""

    // Drafting
    @Published var tone: Tone { didSet { UserDefaults.standard.set(tone.rawValue, forKey: Keys.tone) } }
    @Published var activeModifiers: Set<DraftModifier> = []
    @Published var translateLanguage = ""
    @Published var drafts: [Draft] = []
    @Published var isGenerating = false
    @Published var generationError: String?
    @Published var statusMessage: String?
    /// True after Insert when Accessibility is required for direct insertion.
    @Published private(set) var accessibilityPermissionRequired = false
    /// True for the full duration of `deleteAllLocalData()`, from the moment
    /// it's invoked until every barrier (cancel download, drain generation,
    /// unload, remove files, reset settings) has completed. Lets the Privacy
    /// UI disable/relabel the delete button, and guards generate/hotkey/
    /// removeModel from racing a wipe that's already unlinking model files.
    @Published private(set) var isDeletingLocalData = false

    // Settings
    @Published var contextDepth: Int { didSet { UserDefaults.standard.set(contextDepth, forKey: Keys.contextDepth) } }
    @Published var draftCount: Int { didSet { UserDefaults.standard.set(draftCount, forKey: Keys.draftCount) } }
    @Published var styleExamples: [String] { didSet { UserDefaults.standard.set(styleExamples, forKey: Keys.styleExamples) } }

    // Onboarding
    @Published var showOnboarding: Bool

    private var regenerationNonce = 0
    private var generateTask: Task<Void, Never>?
    private var idleUnloadTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var deleteAllDataTask: Task<Void, Never>?
    /// When set (e.g. by the global hotkey), the top draft is auto-inserted into
    /// Messages once generation finishes. Never auto-sends (FR-16).
    private var autoInsertAfterGenerate = false

    enum Keys {
        static let tone = "defaultTone"
        static let contextDepth = "contextDepth"
        static let draftCount = "draftCount"
        static let styleExamples = "styleExamples"
        static let onboarded = "didCompleteOnboarding"
    }

    init(checkingModel: Bool = false) {
        let defaults = checkingModel ? UserDefaults(suiteName: UUID().uuidString)! : UserDefaults.standard
        self.tone = defaults.string(forKey: Keys.tone).flatMap(Tone.init(rawValue:)) ?? .warm
        let depth = defaults.integer(forKey: Keys.contextDepth)
        self.contextDepth = depth == 0 ? 20 : depth
        let storedCount = defaults.integer(forKey: Keys.draftCount)
        self.draftCount = storedCount == 0 ? 3 : min(4, max(2, storedCount))
        self.styleExamples = defaults.stringArray(forKey: Keys.styleExamples) ?? []
        self.showOnboarding = !defaults.bool(forKey: Keys.onboarded)

        self.handoff = AccessibilityInserter()
        #if MLX_ENABLED
        self.generator = MLXReplyGenerator(tier: modelManager.selectedTier)
        self.generatorTier = modelManager.selectedTier
        #elseif QWEN_ENABLED
        self.generator = QwenGenerator()
        #else
        self.generator = MockReplyGenerator()
        #endif

        // Forward model install/remove changes so the Generate gate/hint
        // (isGenerateBlockedByMissingModel / missingModelHint) re-renders even
        // though they're only read from modelManager, not published here —
        // otherwise a remove/re-download from the separate Settings scene
        // leaves the button stuck until the next unrelated click (Task 10 fix 2).
        modelManager.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
    }

    /// Returns the generator for the currently-selected tier, rebuilding it if the
    /// user switched tiers (otherwise a tier change would have no effect until the
    /// app restarts). Callers must have already drained any prior generation
    /// (see `generate()`) before calling this: on a tier switch it fully awaits
    /// the old generator's `unload()` before constructing/returning the new one,
    /// so the old and new models are never resident (loading) at the same time.
    private func currentGenerator() async -> ReplyGenerator {
        #if MLX_ENABLED
        if generatorTier != modelManager.selectedTier {
            let previous = generator
            await previous.unload()
            let newGenerator = MLXReplyGenerator(tier: modelManager.selectedTier)
            generator = newGenerator
            generatorTier = modelManager.selectedTier
            return newGenerator
        }
        #endif
        return generator
    }

    /// True for a build with local inference.
    var usingRealModel: Bool {
        #if MLX_ENABLED || QWEN_ENABLED
        true
        #else
        false
        #endif
    }

    /// Guard for generation when the selected real model tier is missing.
    var isGenerateBlockedByMissingModel: Bool {
        #if QWEN_ENABLED
        QwenModelInfo.bundled == nil || Bundle.main.url(forResource: "ReplyLocal-Qwen", withExtension: "gguf") == nil
        #else
        usingRealModel && !modelManager.isInstalled(modelManager.selectedTier)
        #endif
    }

    var missingModelHint: String? {
        guard isGenerateBlockedByMissingModel else { return nil }
        #if QWEN_ENABLED
        return "The Qwen model or its training report is missing or incompatible. Rebuild with a verified export."
        #else
        return "Download the \(modelManager.selectedTier.displayName) model in Settings before generating."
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

    #if QWEN_ENABLED
    func waitForDrafts() async { await generateTask?.value }
    #endif

    func stopGenerating() {
        generateTask?.cancel()
        isGenerating = false
        autoInsertAfterGenerate = false
        scheduleIdleUnload()
    }

    private func contextDidChange() {
        if isGenerating { stopGenerating() }
        replyIntent = ""
        drafts = []
        generationError = nil
        statusMessage = nil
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
        let count = draftCount
        let mods = buildModifiers()
        let styles = styleExamples
        let language = translateLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
        let nonce = regenerationNonce
        let autoInsert = autoInsertAfterGenerate
        let intent = replyIntent.trimmingCharacters(in: .whitespacesAndNewlines)
        autoInsertAfterGenerate = false

        guard !isDeletingLocalData else {
            generationError = "Local data is being deleted — try again in a moment."
            Diagnostics.log("generate: blocked deleteAllLocalData in progress")
            return
        }
        #if QWEN_ENABLED
        guard intent.utf8.count <= 240 else {
            generationError = "Please shorten your direction so the model can use all of it."
            return
        }
        #endif
        if let hint = missingModelHint {
            generationError = hint
            return
        }

        let previousTask = generateTask
        previousTask?.cancel()
        idleUnloadTask?.cancel()
        drafts = []
        generationError = nil
        statusMessage = nil
        isGenerating = true

        generateTask = Task { [weak self] in
            guard let self else { return }

            // Let the previous generation Task fully end — and, on a tier
            // switch, let currentGenerator() fully await the old model's
            // unload() — before touching the generator. Without this a new
            // generation could start (and begin loading a new tier) while the
            // just-cancelled one was still draining/unloading, transiently
            // double-loading models (Task 10-style race).
            _ = await previousTask?.value
            guard !Task.isCancelled else { return }
            let gen = await self.currentGenerator()
            guard !Task.isCancelled else { return }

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

            guard !Task.isCancelled else { return }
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
                count: count,
                styleExamples: styles,
                targetLanguage: language.isEmpty ? nil : language,
                regenerationNonce: nonce,
                intent: intent
            )
            Diagnostics.log("generate start: manual=\(manual) real=\(self.usingRealModel) turns=\(context.turns.count)")

            var working: [Int: Draft] = [:]
            do {
                for try await event in gen.generate(request) {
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
                    self.drafts = working.keys.sorted().compactMap { working[$0] }
                }
                // Cancellation can terminate a stream without throwing. Never insert a stale result.
                guard !Task.isCancelled else { return }
                // A reconciled-empty phantom draft (e.g. a speculatively-started
                // index the final parse later deduped away) must never linger
                // as an empty card — trim it only now that streaming is done.
                self.drafts.removeAll { $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                self.isGenerating = false
                Diagnostics.log("generate done: drafts=\(self.drafts.count)")
                if autoInsert, let top = self.drafts.first {
                    self.insert(top)
                }
                self.scheduleIdleUnload()
            } catch {
                guard !Task.isCancelled else { return }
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
        drafts[index] = Draft(id: original.id, text: text, tone: original.tone, isEdited: true)
    }

    func insert(_ draft: Draft) {
        guard let conversation = currentConversation() else {
            statusMessage = "No conversation selected."
            return
        }
        Task { [weak self] in
            guard let self else { return }
            let result = await self.handoff.insert(draft.text, for: conversation)
            self.accessibilityPermissionRequired = result.requiresAccessibilityPermission
            if case .accessibilityPermissionRequired = result {
                self.permissions.promptAccessibilityIfNeeded()
            }
            self.statusMessage = Self.describe(result)
        }
    }

    /// Triggers the system Accessibility prompt and opens the Accessibility pane in System Settings.
    func openAccessibilitySettings() {
        permissions.promptAccessibilityIfNeeded()
        if let url = URL(string: Permission.accessibility.settingsURLString) {
            NSWorkspace.shared.open(url)
        }
    }

    /// Clears the accessibility-permission banner once the user has granted Accessibility.
    func refreshAccessibilityPermission() {
        guard permissions.accessibilityStatus() == .granted else { return }
        accessibilityPermissionRequired = false
        if statusMessage == Self.describe(.accessibilityPermissionRequired) {
            statusMessage = nil
        }
    }

    static func describe(_ result: HandoffResult) -> String {
        switch result {
        case .inserted:
            return "Inserted into Messages — review it, then press Return to send."
        case .copiedToClipboard:
            return "Copied to clipboard — paste into Messages with ⌘V."
        case .accessibilityPermissionRequired:
            return "Copied to clipboard. Enable Accessibility to insert directly into Messages."
        case .blockedRecipientMismatch(let expected, let found):
            return "Blocked for safety: Messages is showing “\(found)”, not “\(expected)”. Open the right conversation and try again."
        case .failed(let message):
            return message
        }
    }

    // MARK: - Global hotkey (Flow C)

    private static let hotkeyRegistrationFailurePrefix =
        "Couldn't register \(GlobalHotkey.displayName) hotkey: "

    func installHotkeyIfNeeded() {
        guard !hotkeyInstalled else { return }
        let result = GlobalHotkey.shared.register { [weak self] in
            self?.quickDraftForFocusedConversation()
        }
        switch result {
        case .success:
            hotkeyInstalled = true
            if let statusMessage, statusMessage.hasPrefix(Self.hotkeyRegistrationFailurePrefix) {
                self.statusMessage = nil
            }
        case .failure(let error):
            hotkeyInstalled = false
            statusMessage = Self.hotkeyRegistrationFailurePrefix + error.userFriendlyDescription
            Diagnostics.log(
                "hotkey registration failed stage=\(error.stage) osStatus=\(error.osStatus) message=\(error.userFriendlyDescription)"
            )
        }
    }

    /// Drafts replies for the conversation currently focused in Messages (Flow C).
    func quickDraftForFocusedConversation() {
        bringMainWindowToFront()

        // Without this guard, the hotkey can re-enter generate() while a prior
        // generation is still draining — and if that overlaps a tier switch,
        // the old tier's weights may still be resident when the new tier's
        // preflight runs, causing a spurious insufficientMemory on 8 GB
        // (Task 10 fix 3).
        guard !isGenerating else {
            statusMessage = "Already generating — one moment."
            return
        }

        guard !isDeletingLocalData else {
            statusMessage = "Local data is being deleted — try again in a moment."
            return
        }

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

    /// Removes one model tier after draining any active generation stream.
    func removeModel(_ tier: ModelTier) {
        guard !isDeletingLocalData else { return }
        let pending = generateTask
        generateTask?.cancel()
        isGenerating = false
        #if MLX_ENABLED
        let shouldUnload = modelManager.selectedTier == tier || generatorTier == tier
        let oldGenerator = shouldUnload ? generator : nil
        #endif
        Task { [weak self] in
            guard let self else { return }
            _ = await pending?.value
            #if MLX_ENABLED
            if let oldGenerator {
                await oldGenerator.unload()
            }
            #endif
            self.modelManager.remove(tier)
        }
    }

    /// Deletes all local data in one action (NFR-4): models, style examples, drafts, settings.
    ///
    /// Guarded by `isDeletingLocalData` against both a second concurrent call
    /// (re-entrant taps on the destructive button) and races with
    /// generate/hotkey/removeModel while a wipe is in flight. No file is
    /// removed until every barrier ahead of it has fully drained: the active
    /// download is cancelled and awaited, the active generation is awaited,
    /// and the generator's model is unloaded — only then do we unlink model
    /// directories owned by this app, so we never delete weights a load or
    /// generation is still reading.
    func deleteAllLocalData() {
        guard !isDeletingLocalData else { return }
        isDeletingLocalData = true
        // Synchronous, before any await below: closes the window in which
        // ModelManager.select()/startDownload() could otherwise start fresh
        // work (its `state` alone can still read `.installed`/`.idle` for the
        // whole wipe) before this Task's own barriers even begin.
        modelManager.beginReset()
        statusMessage = nil

        let pendingGeneration = generateTask
        pendingGeneration?.cancel()
        idleUnloadTask?.cancel()
        isGenerating = false
        let oldGenerator = generator

        deleteAllDataTask = Task { [weak self] in
            guard let self else { return }
            await self.modelManager.cancelDownloadAndWait()
            _ = await pendingGeneration?.value
            await oldGenerator.unload()

            // A model in the signed app bundle and unrelated Hugging Face caches
            // are outside this app’s per-user data.
            #if !QWEN_ENABLED
            for tier in ModelTier.allCases { self.modelManager.remove(tier) }
            #endif
            self.modelManager.resetAfterDeletingAllData()

            self.tone = .warm
            self.contextDepth = 20
            self.draftCount = 3
            self.styleExamples = []
            self.drafts = []
            self.manualInputText = ""
            self.replyIntent = ""
            self.activeModifiers = []
            self.translateLanguage = ""
            self.generationError = nil
            self.regenerationNonce = 0
            let defaults = UserDefaults.standard
            [Keys.tone, Keys.contextDepth, Keys.draftCount, Keys.styleExamples].forEach(defaults.removeObject(forKey:))

            self.isDeletingLocalData = false
            self.statusMessage = "All local ReplyLocal data was deleted."
        }
    }
}
