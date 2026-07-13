import Foundation
import Combine
import ReplyLocalCore

/// App-facing orchestrator for the model lifecycle (FR-1/2/3): memory-aware tier
/// recommendation, resumable checksummed download, and switch/remove. Built on the
/// tested Core pieces (`MemoryAdvisor`, `ModelStorage`, `HuggingFaceModelDownloader`).
@MainActor
final class ModelManager: ObservableObject {
    enum DownloadState: Equatable {
        case idle
        case listing
        case downloading(Double)
        case verifying
        case cancelling
        case installed
        case failed(String)
    }

    @Published var selectedTier: ModelTier
    @Published private(set) var recommendedTier: ModelTier
    @Published private(set) var state: DownloadState = .idle
    @Published private(set) var installedTiers: [ModelTier] = []
    /// True for the full duration of `AppState.deleteAllLocalData()`'s async
    /// barriers (cancel download → drain generation → unload → remove files →
    /// reset). Set synchronously by `beginReset()` before any of those awaits
    /// start, so `select()`/`startDownload()` can't slip in and start a fresh
    /// download/selection while model files are about to be unlinked — even
    /// though `state` itself may still show a stale `.installed`/`.idle` from
    /// before the wipe began.
    @Published private(set) var isResetting = false

    let advisor: MemoryAdvisor
    private let storage: ModelStorage
    private let downloader: ModelDownloading
    private var downloadTask: Task<Void, Never>?
    /// Identifies the currently-active `startDownload()` attempt. Every
    /// progress/state/finish helper the download Task calls back into must
    /// prove its `id` still matches this before mutating anything — this is
    /// what makes a stale task's completion unable to clobber a newer
    /// download's task/state (see the race documented on `cancelDownloadAndWait`).
    private var activeDownloadID: UUID?

    private static let selectedTierKey = "selectedModelTier"

    init(advisor: MemoryAdvisor = MemoryAdvisor(),
         storage: ModelStorage = ModelStorage(),
         downloader: ModelDownloading = HuggingFaceModelDownloader()) {
        self.advisor = advisor
        self.storage = storage
        self.downloader = downloader
        let recommended = advisor.recommendedTier
        self.recommendedTier = recommended
        // Use a saved tier only if it still fits this machine's memory; otherwise
        // fall back to the recommendation. This drops a previously-saved tier that
        // is too large for the Mac (e.g. an old "efficient"/E2B choice on 8GB).
        let saved = UserDefaults.standard.string(forKey: Self.selectedTierKey).flatMap(ModelTier.init(rawValue:))
        if let saved, advisor.selectableTiers().contains(saved) {
            self.selectedTier = saved
        } else {
            self.selectedTier = recommended
        }
        self.installedTiers = storage.installedTiers()
        if storage.isInstalled(selectedTier) { state = .installed }
    }

    var physicalMemoryGB: Double { advisor.physicalMemoryGB }
    var selectableTiers: [ModelTier] { advisor.selectableTiers() }

    /// True while a download is in flight or winding down, OR a full local-data
    /// wipe is resetting this manager's state. Selecting a different tier or
    /// starting a second download while busy is how a captured, in-progress
    /// download can complete and mark the *newly* selected (but undownloaded)
    /// tier as installed (defect C) — so both are guarded on this. Including
    /// `isResetting` closes the wipe/download race: without it, `state` alone
    /// can still read `.installed`/`.idle` for the whole wipe (it isn't forced
    /// to `.cancelling` unless a download happened to be active), letting
    /// `select()`/`startDownload()` start fresh work mid-wipe.
    var isBusy: Bool {
        if isResetting { return true }
        switch state {
        case .listing, .downloading, .verifying, .cancelling: return true
        case .idle, .installed, .failed: return false
        }
    }

    func isInstalled(_ tier: ModelTier) -> Bool { storage.isInstalled(tier) }
    func sizeOnDisk(_ tier: ModelTier) -> Int64 { storage.sizeOnDisk(tier) }

    func select(_ tier: ModelTier) {
        guard !isBusy else { return }
        selectedTier = tier
        UserDefaults.standard.set(tier.rawValue, forKey: Self.selectedTierKey)
        state = storage.isInstalled(tier) ? .installed : .idle
    }

    func startDownload() {
        guard !isBusy else { return }
        let tier = selectedTier
        let id = UUID()
        activeDownloadID = id
        state = .listing
        downloadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let directory = try self.storage.prepareDirectory(for: tier)
                let files = try await self.downloader.remoteFiles(for: tier)
                self.updateProgress(tier, id, 0)
                try await self.downloader.download(files, to: directory) { fraction in
                    Task { @MainActor [weak self] in self?.updateProgress(tier, id, fraction) }
                }
                // Beyond per-file checksums: require the files a usable snapshot
                // needs (config/weights/tokenizer/chat template) before marking
                // the tier installed, so a partial download is retried, not loaded.
                self.setStateIfActive(tier, id, .verifying)
                guard self.storage.verifyEssentialFiles(for: tier) else {
                    // Set the final state FIRST, while `id` is still active —
                    // `finishDownload` nils `activeDownloadID`, and
                    // `setStateIfActive` requires it to still match `id`.
                    // Clearing it first would make every state transition
                    // below silently no-op, leaving the UI stuck busy.
                    self.setStateIfActive(
                        tier, id, .failed("The download finished but some files are missing. Please try again."))
                    self.finishDownload(id)
                    return
                }
                try self.storage.markInstalled(tier)
                // Reflects what is actually on disk regardless of the current
                // selection/cancellation state — only the *state*
                // (installed/idle/failed) shown to the user is gated below.
                self.installedTiers = self.storage.installedTiers()
                self.setStateIfActive(tier, id, .installed)
                self.finishDownload(id)
            } catch is CancellationError {
                self.setStateIfActive(tier, id, self.storage.isInstalled(tier) ? .installed : .idle)
                self.finishDownload(id)
            } catch ModelDownloadError.cancelled {
                self.setStateIfActive(tier, id, self.storage.isInstalled(tier) ? .installed : .idle)
                self.finishDownload(id)
            } catch {
                self.setStateIfActive(tier, id, .failed(error.localizedDescription))
                self.finishDownload(id)
            }
        }
    }

    /// UI-facing, fire-and-forget wrapper: launches the async cancellation and
    /// returns immediately so SwiftUI button actions (which are synchronous)
    /// can call it directly.
    func cancelDownload() {
        Task { [weak self] in
            await self?.cancelDownloadAndWait()
        }
    }

    /// Cancels the active download and waits for its Task to actually finish
    /// before restoring state, so a caller that awaits this is guaranteed the
    /// prior download can no longer race a subsequent select/startDownload
    /// into showing the wrong tier as installed.
    ///
    /// This is the sole barrier that resolves `.cancelling` back to
    /// idle/installed. There used to be a race here: this function captured
    /// `downloadTask`, the cancelled task's own catch block self-cleared
    /// (`downloadTask = nil`, `state = .idle`) while this function was still
    /// suspended on `await task.value`, a *new* `startDownload()` started
    /// (since the manager briefly looked idle), and then this function woke
    /// up and unconditionally clobbered the NEW task/state. Two things close
    /// that race, together:
    ///  1. `activeDownloadID` is captured here alongside the task, and
    ///     re-checked after the `await` — mutating `downloadTask`/`state`
    ///     only if it still matches. A newer download would have already
    ///     minted and installed its own id, so this becomes a no-op instead
    ///     of clobbering it — even if some future change allowed a new
    ///     download to start while one is being cancelled.
    ///  2. The cancelled task's own helpers (`finishDownload`,
    ///     `setStateIfActive`) refuse to touch `downloadTask`/`state` while
    ///     `state == .cancelling`, deferring entirely to this function. Since
    ///     this function sets `.cancelling` *before* calling `task.cancel()`,
    ///     and everything here runs on `@MainActor` with no `await` in
    ///     between, the cancelled task can only ever observe `.cancelling`
    ///     already set by the time its own cancellation is processed — so in
    ///     practice `activeDownloadID` is still exactly what was captured
    ///     below when the `await` returns, and check (1) is a defensive
    ///     backstop rather than something that fires today.
    func cancelDownloadAndWait() async {
        guard let task = downloadTask, let id = activeDownloadID else {
            state = storage.isInstalled(selectedTier) ? .installed : .idle
            return
        }
        state = .cancelling
        task.cancel()
        await task.value
        // Idempotent: a second concurrent `cancelDownloadAndWait()` call for
        // the same download re-captures the same (already-finished) task/id,
        // finds `activeDownloadID` already cleared by the first caller, and
        // no-ops here instead of restoring state a second time.
        guard activeDownloadID == id else { return }
        downloadTask = nil
        activeDownloadID = nil
        state = storage.isInstalled(selectedTier) ? .installed : .idle
    }

    func remove(_ tier: ModelTier) {
        try? storage.remove(tier)
        installedTiers = storage.installedTiers()
        if tier == selectedTier { state = .idle }
    }

    /// Marks the manager busy for a full local-data wipe. Must be called
    /// synchronously by `AppState.deleteAllLocalData()` — before any of its
    /// `await`s — so there is no window in which `select()`/`startDownload()`
    /// can start new work before the wipe's own barriers (which run
    /// asynchronously) have even begun. Cleared only once `resetAfterDeletingAllData()`
    /// has finished resetting selection/installed-state (never by
    /// `cancelDownloadAndWait()`, which the wipe still calls and which must
    /// keep working normally while `isResetting` is true).
    func beginReset() {
        isResetting = true
    }

    /// Resets tier selection/installed-state bookkeeping after `AppState` has
    /// already removed every tier's files (and the HF cache) during a full
    /// data wipe (`deleteAllLocalData()`). Only resets state — it does not
    /// touch `downloadTask` or start a new download; the caller must have
    /// already awaited `cancelDownloadAndWait()` before removing any files.
    /// Clears `isResetting` (set by `beginReset()`) last, only once selected
    /// tier/installed tiers/state/the saved-tier default are all reset, so
    /// `isBusy` stays true for the entire reset.
    func resetAfterDeletingAllData() {
        installedTiers = storage.installedTiers()
        selectedTier = recommendedTier
        UserDefaults.standard.removeObject(forKey: Self.selectedTierKey)
        state = .idle
        isResetting = false
    }

    /// Clears `downloadTask`/`activeDownloadID` for the download that captured
    /// `id` — but only if `id` is still the active download AND no barrier
    /// (`cancelDownloadAndWait`) already owns finalizing state, signaled by
    /// `state == .cancelling`. In that case `cancelDownloadAndWait` clears
    /// these itself once its `await task.value` returns.
    ///
    /// CALL ORDER: every non-barrier completion path must call
    /// `setStateIfActive` FIRST and `finishDownload` SECOND. This nils
    /// `activeDownloadID`, which is exactly the guard `setStateIfActive`
    /// checks — calling this first would make the state update after it
    /// silently no-op (id no longer "active"), leaving `state` stuck on
    /// whatever it last was (e.g. `.verifying`/`.downloading`) forever, with
    /// the UI reading as permanently busy.
    private func finishDownload(_ id: UUID) {
        guard activeDownloadID == id, state != .cancelling else { return }
        downloadTask = nil
        activeDownloadID = nil
    }

    /// Only shows `newState` if `id` is still the active download, the tier
    /// it captured is still the CURRENT selection (defect C), and no barrier
    /// (`cancelDownloadAndWait`) already owns finalizing state. That last
    /// check is what stops a task's own cancellation catch block from
    /// flipping `.cancelling` back to idle/installed itself — only the
    /// barrier that set `.cancelling` is allowed to clear it.
    ///
    /// CALL ORDER: call this BEFORE `finishDownload` in every completion
    /// path — see the note there.
    private func setStateIfActive(_ tier: ModelTier, _ id: UUID, _ newState: DownloadState) {
        guard activeDownloadID == id, state != .cancelling, selectedTier == tier else { return }
        state = newState
    }

    private func updateProgress(_ tier: ModelTier, _ id: UUID, _ fraction: Double) {
        guard activeDownloadID == id, selectedTier == tier else { return }
        switch state {
        case .verifying, .installed, .cancelling: break
        default: state = .downloading(fraction)
        }
    }
}
