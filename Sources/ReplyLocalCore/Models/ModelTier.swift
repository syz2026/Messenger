import Foundation

/// Quality tiers, all Apache-2.0 and run on-device via MLX. Tier selection respects
/// the machine's memory headroom (PRD §6.1). `.compact` (Gemma 3 1B) exists so
/// low-memory Macs (e.g. 8GB) have a model that loads reliably; the Gemma 4 tiers
/// need more free unified memory than an 8GB machine typically has. `.balanced`
/// (Gemma 4 E4B) is the highest-quality model the MLX registry currently ships.
public enum ModelTier: String, CaseIterable, Sendable, Identifiable, Codable {
    case compact     // Gemma 3 1B (QAT) — low-memory default
    case efficient   // Gemma 4 E2B
    case balanced    // Gemma 4 E4B — top tier

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .compact:   return "Compact"
        case .efficient: return "Efficient"
        case .balanced:  return "Balanced"
        }
    }

    public var modelName: String {
        switch self {
        case .compact:   return "Gemma 3 1B"
        case .efficient: return "Gemma 4 E2B"
        case .balanced:  return "Gemma 4 E4B"
        }
    }

    /// MLX-format weights repository on Hugging Face (4-bit quantized). Matches the
    /// id of the model `MLXReplyGenerator` actually loads from `LLMRegistry`.
    public var huggingFaceRepo: String {
        switch self {
        case .compact:   return "mlx-community/gemma-3-1b-it-qat-4bit"
        case .efficient: return "mlx-community/gemma-4-e2b-it-4bit"
        case .balanced:  return "mlx-community/gemma-4-e4b-it-4bit"
        }
    }

    /// Approximate on-disk download size, for the first-run size disclosure (FR-1).
    public var approxDownloadBytes: Int64 {
        switch self {
        case .compact:   return 1_000_000_000   // ~1.0 GB
        case .efficient: return 3_600_000_000   // ~3.6 GB
        case .balanced:  return 6_900_000_000   // ~6.9 GB
        }
    }

    /// Minimum unified memory (GB) before a tier may be recommended. Tuned for real
    /// headroom: Gemma 4 E2B (~3.6 GB) needs more than an 8 GB machine spares, so it
    /// requires ~12 GB; 8 GB Macs get `.compact`.
    public var minMemoryGB: Int {
        switch self {
        case .compact:   return 4
        case .efficient: return 12
        case .balanced:  return 16
        }
    }

    public var contextWindow: String {
        switch self {
        case .compact:              return "32K"
        case .efficient, .balanced: return "128K"
        }
    }

    public var summary: String {
        switch self {
        case .compact:   return "Smallest and fastest. Best for 8GB Macs."
        case .efficient: return "Fast, low memory. For 12-16GB Macs."
        case .balanced:  return "Best quality; still fast. For 16GB+ Macs."
        }
    }
}
