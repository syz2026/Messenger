import Foundation

/// Recommends a model tier based on the machine's unified memory, never exceeding
/// safe headroom (FR-1, NFR-10). The recommendation is a default; the user can
/// override within the tiers that physically fit.
public struct MemoryAdvisor: Sendable {
    public let physicalMemoryBytes: UInt64

    public init(physicalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory) {
        self.physicalMemoryBytes = physicalMemoryBytes
    }

    public var physicalMemoryGB: Double {
        Double(physicalMemoryBytes) / 1_073_741_824.0
    }

    /// Whether a tier's minimum memory requirement is satisfied on this machine.
    public func fits(_ tier: ModelTier) -> Bool {
        physicalMemoryGB + 0.5 >= Double(tier.minMemoryGB)  // small tolerance for reported RAM
    }

    /// The highest-quality tier that fits, defaulting to Compact on low-memory Macs.
    public var recommendedTier: ModelTier {
        for tier in [ModelTier.balanced, .efficient, .compact] where fits(tier) {
            return tier
        }
        return .compact
    }

    /// Tiers the user may select (those that fit), always including Compact.
    public func selectableTiers() -> [ModelTier] {
        let fitting = ModelTier.allCases.filter { fits($0) }
        return fitting.isEmpty ? [.compact] : fitting
    }
}
