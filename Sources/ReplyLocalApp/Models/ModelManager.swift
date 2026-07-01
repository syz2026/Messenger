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
        case installed
        case failed(String)
    }

    @Published var selectedTier: ModelTier
    @Published private(set) var recommendedTier: ModelTier
    @Published private(set) var state: DownloadState = .idle
    @Published private(set) var installedTiers: [ModelTier] = []

    let advisor: MemoryAdvisor
    private let storage: ModelStorage
    private let downloader: ModelDownloading
    private var downloadTask: Task<Void, Never>?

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

    func isInstalled(_ tier: ModelTier) -> Bool { storage.isInstalled(tier) }
    func sizeOnDisk(_ tier: ModelTier) -> Int64 { storage.sizeOnDisk(tier) }

    func select(_ tier: ModelTier) {
        selectedTier = tier
        UserDefaults.standard.set(tier.rawValue, forKey: Self.selectedTierKey)
        state = storage.isInstalled(tier) ? .installed : .idle
    }

    func startDownload() {
        let tier = selectedTier
        downloadTask?.cancel()
        state = .listing
        downloadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let directory = try self.storage.prepareDirectory(for: tier)
                let files = try await self.downloader.remoteFiles(for: tier)
                self.updateProgress(0)
                try await self.downloader.download(files, to: directory) { fraction in
                    Task { @MainActor [weak self] in self?.updateProgress(fraction) }
                }
                self.state = .verifying
                try self.storage.markInstalled(tier)
                self.installedTiers = self.storage.installedTiers()
                self.state = .installed
            } catch is CancellationError {
                self.state = .idle
            } catch {
                self.state = .failed(error.localizedDescription)
            }
        }
    }

    func cancelDownload() {
        downloadTask?.cancel()
        downloadTask = nil
        state = storage.isInstalled(selectedTier) ? .installed : .idle
    }

    func remove(_ tier: ModelTier) {
        try? storage.remove(tier)
        installedTiers = storage.installedTiers()
        if tier == selectedTier { state = .idle }
    }

    private func updateProgress(_ fraction: Double) {
        switch state {
        case .verifying, .installed: break
        default: state = .downloading(fraction)
        }
    }
}
