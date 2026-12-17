import Foundation

/// Tone presets (FR-9, PRD §7.5). The `instruction` text is injected into the prompt.
public enum Tone: String, CaseIterable, Sendable, Identifiable, Codable {
    case warm, casual, professional, concise, funny, apologetic, firm

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .warm: return "Warm"
        case .casual: return "Casual"
        case .professional: return "Professional"
        case .concise: return "Concise"
        case .funny: return "Funny"
        case .apologetic: return "Apologetic"
        case .firm: return "Firm"
        }
    }

    public var systemImage: String {
        switch self {
        case .warm: return "heart"
        case .casual: return "hand.wave"
        case .professional: return "briefcase"
        case .concise: return "scissors"
        case .funny: return "face.smiling"
        case .apologetic: return "hands.sparkles"
        case .firm: return "hand.raised"
        }
    }

    /// Prompt guidance describing the desired voice.
    public var instruction: String {
        switch self {
        case .warm: return "warm, friendly, and caring"
        case .casual: return "casual and relaxed, like texting a close friend"
        case .professional: return "professional, polished, and courteous"
        case .concise: return "very concise and to the point"
        case .funny: return "light-hearted and playful, with a touch of humor"
        case .apologetic: return "apologetic, understanding, and gracious"
        case .firm: return "firm, clear, and assertive while remaining polite"
        }
    }

    /// Some tones read better with a lower sampling temperature than the
    /// Gemma default of 1.0 (more literal / conservative).
    public var temperatureOverride: Float? {
        switch self {
        case .professional, .concise: return 0.7
        case .firm: return 0.85
        default: return nil
        }
    }
}

/// One-tap adjustments (PRD §7.5).
public enum DraftModifier: Sendable, Equatable, Hashable {
    case shorter
    case longer
    case moreFormal
    case addEmoji
    case translate(String)

    public var instruction: String {
        switch self {
        case .shorter: return "Make the reply shorter."
        case .longer: return "Add a little more detail to the reply."
        case .moreFormal: return "Make the reply more formal."
        case .addEmoji: return "Include one or two tasteful emoji."
        case .translate(let language): return "Write the reply in \(language)."
        }
    }

    /// The four one-tap chips shown in both apps' drafting UIs.
    public static let quickModifiers: [DraftModifier] = [.shorter, .longer, .moreFormal, .addEmoji]

    public var displayName: String {
        switch self {
        case .shorter: return "Shorter"
        case .longer: return "Longer"
        case .moreFormal: return "More formal"
        case .addEmoji: return "Add emoji"
        case .translate(let language): return "Translate: \(language)"
        }
    }

    /// SF Symbol used for the modifier chip in the UI.
    public var systemImage: String {
        switch self {
        case .shorter: return "arrow.down.right.and.arrow.up.left"
        case .longer: return "arrow.up.left.and.arrow.down.right"
        case .moreFormal: return "textformat.size"
        case .addEmoji: return "face.smiling.inverse"
        case .translate: return "globe"
        }
    }
}

/// Sampling defaults from the Gemma 4 model card (PRD Appendix B).
public struct SamplingParameters: Sendable, Equatable {
    public var temperature: Float
    public var topP: Float
    public var topK: Int
    public var maxTokens: Int
    /// Optional repetition penalty (the iOS MVP shipped 1.05 for multi-draft passes).
    public var repetitionPenalty: Float?

    public init(temperature: Float = 1.0,
                topP: Float = 0.95,
                topK: Int = 64,
                maxTokens: Int = 200,
                repetitionPenalty: Float? = nil) {
        self.temperature = temperature
        self.topP = topP
        self.topK = topK
        self.maxTokens = maxTokens
        self.repetitionPenalty = repetitionPenalty
    }

    public static let gemmaDefault = SamplingParameters()

    /// Budget for emitting several sentinel-separated drafts in ONE generation
    /// pass (a typical reply is ≤ ~120 tokens; extra room covers 2-4 of them).
    public static let gemmaMultiDraft = SamplingParameters(maxTokens: 320, repetitionPenalty: 1.05)

    /// Apply a tone's optional temperature override (e.g. more literal for
    /// "Professional"/"Concise").
    public func adjusted(for tone: Tone) -> SamplingParameters {
        guard let override = tone.temperatureOverride else { return self }
        var copy = self
        copy.temperature = override
        return copy
    }
}

/// A request to draft replies for a conversation.
public struct DraftRequest: Sendable, Equatable {
    public var context: ConversationContext
    public var tone: Tone
    public var modifiers: [DraftModifier]
    public var count: Int
    public var styleExamples: [String]
    public var targetLanguage: String?
    public var sampling: SamplingParameters
    /// Private, per-conversation direction supplied for this generation only.
    public var intent: String
    /// Bumped on "Regenerate" so generators can produce fresh alternatives (FR-11).
    public var regenerationNonce: Int

    public init(context: ConversationContext,
                tone: Tone = .warm,
                modifiers: [DraftModifier] = [],
                count: Int = 3,
                styleExamples: [String] = [],
                targetLanguage: String? = nil,
                sampling: SamplingParameters = .gemmaDefault,
                regenerationNonce: Int = 0,
                intent: String = "") {
        self.context = context
        self.tone = tone
        self.modifiers = modifiers
        self.count = min(max(count, 1), 4)
        self.styleExamples = styleExamples
        self.targetLanguage = targetLanguage
        self.sampling = sampling
        self.regenerationNonce = regenerationNonce
        self.intent = intent
    }
}

/// A generated reply draft (always AI-generated and requiring review, FR-19; the
/// "AI-generated" label is shown in the draft card UI).
public struct Draft: Identifiable, Sendable, Equatable {
    public let id: UUID
    public var text: String
    public let tone: Tone
    /// True once the user has edited the text inline (FR-10) — streamed updates
    /// must not overwrite a user's edit.
    public var isEdited: Bool

    public init(id: UUID = UUID(), text: String, tone: Tone, isEdited: Bool = false) {
        self.id = id
        self.text = text
        self.tone = tone
        self.isEdited = isEdited
    }
}

/// Streaming events emitted while drafts are generated (FR-12).
public enum DraftEvent: Sendable, Equatable {
    case draftStarted(index: Int, tone: Tone)
    case token(index: Int, text: String)
    case draftFinished(index: Int, fullText: String)
    case allFinished
}
