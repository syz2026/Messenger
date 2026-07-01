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

    public func isInstalled(_ tier: ModelTier) -> Bool {
        FileManager.default.fileExists(atPath: markerURL(for: tier).path)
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
