import Foundation

/// Manages on-disk storage of model weights in Application Support, excluded from
/// iCloud/Time Machine backup (FR-2, NFR-4). Weights are never bundled with the app.
public struct ModelStorage: Sendable {
    public let baseDirectory: URL
    private let completionMarker = ".complete"

    public init(baseDirectory: URL? = nil) {
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            let appSupport = (try? FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask,
                appropriateFor: nil, create: true))
                ?? FileManager.default.temporaryDirectory
            self.baseDirectory = appSupport
                .appendingPathComponent("ReplyLocal", isDirectory: true)
                .appendingPathComponent("Models", isDirectory: true)
        }
    }

    public func directory(for tier: ModelTier) -> URL {
        baseDirectory.appendingPathComponent(tier.rawValue, isDirectory: true)
    }

    /// Creates the tier directory and marks the model tree as excluded from backup.
    @discardableResult
    public func prepareDirectory(for tier: ModelTier) throws -> URL {
        let dir = directory(for: tier)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        excludeFromBackup(baseDirectory)
        excludeFromBackup(dir)
        return dir
    }

    /// True only when the completion marker exists AND the snapshot has every
    /// essential file. A marker alone is not sufficient (defect A): a stale
    /// `.complete` marker with missing essentials must not report installed,
    /// or AppState/UI would show the tier as ready while MLX silently falls
    /// back to the HF registry/network to find a loadable snapshot.
    public func isInstalled(_ tier: ModelTier) -> Bool {
        guard FileManager.default.fileExists(atPath: markerURL(for: tier).path) else { return false }
        return verifyEssentialFiles(for: tier)
    }

    public func markInstalled(_ tier: ModelTier) throws {
        let url = markerURL(for: tier)
        try Data().write(to: url)
        excludeFromBackup(url)
    }

    public func installedTiers() -> [ModelTier] {
        ModelTier.allCases.filter { isInstalled($0) }
    }

    /// Total bytes used by a tier's files on disk.
    public func sizeOnDisk(_ tier: ModelTier) -> Int64 {
        let dir = directory(for: tier)
        guard let enumerator = FileManager.default.enumerator(
            at: dir, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else {
            return 0
        }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if values?.isRegularFile == true {
                total += Int64(values?.fileSize ?? 0)
            }
        }
        return total
    }

    /// Integrity check beyond per-file checksums (ported from the iOS MVP's
    /// FR-2 verification): a usable snapshot needs a config, weights, a
    /// tokenizer, and a chat template. Gemma 4 ships its template only in
    /// chat_template.jinja — without one, every generation throws
    /// `missingChatTemplate`; Gemma 3 QAT embeds it in tokenizer_config.json.
    public func verifyEssentialFiles(for tier: ModelTier) -> Bool {
        let dir = directory(for: tier)
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil) else { return false }
        let names = contents.map { $0.lastPathComponent.lowercased() }
        let hasConfig = names.contains("config.json")
        let hasWeights = names.contains { $0.hasSuffix(".safetensors") }
        let hasTokenizer = names.contains { $0.hasPrefix("tokenizer") }
        let hasChatTemplate = names.contains("chat_template.jinja")
            || names.contains("chat_template.json")
            || names.contains("tokenizer_config.json")
        return hasConfig && hasWeights && hasTokenizer && hasChatTemplate
    }

    /// The tier's snapshot directory iff it is installed — `isInstalled` already
    /// requires the essential-file check, so this is the directory MLX can load
    /// from directly.
    public func usableSnapshotDirectory(for tier: ModelTier) -> URL? {
        guard isInstalled(tier) else { return nil }
        return directory(for: tier)
    }

    /// Deletes a tier's weights, freeing the reported storage (FR-3).
    public func remove(_ tier: ModelTier) throws {
        let dir = directory(for: tier)
        if FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.removeItem(at: dir)
        }
    }

    // MARK: - Private

    private func markerURL(for tier: ModelTier) -> URL {
        directory(for: tier).appendingPathComponent(completionMarker)
    }

    private func excludeFromBackup(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        var mutable = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutable.setResourceValues(values)
    }
}
