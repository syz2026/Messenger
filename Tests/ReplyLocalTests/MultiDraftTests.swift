import Foundation
import ReplyLocalCore

// Coverage for the pieces merged from the iOS MVP: single-pass multi-draft
// prompts, tone temperature overrides, thermal capping, and the snapshot
// integrity check (ported PromptBuilderTests / ModelStateTests behavior).

private func request(text: String = "Are we still on for dinner?",
                     tone: Tone = .warm,
                     modifiers: [DraftModifier] = [],
                     count: Int = 3,
                     nonce: Int = 0) -> DraftRequest {
    DraftRequest(context: ManualContext.fromPasted(text),
                 tone: tone,
                 modifiers: modifiers,
                 count: count,
                 regenerationNonce: nonce)
}

func runMultiDraftTests() {
    let builder = PromptBuilder()

    T.group("multi-draft system prompt: example block matches requested count") {
        for count in [2, 3, 4] {
            let system = builder.multiDraftSystemPrompt(for: request(count: count))
            T.expect(system.contains("exactly \(count)"), "count missing: \(system)")
            T.expect(system.contains("here for \(count) options"), "example intro count missing: \(system)")

            let lines = system.components(separatedBy: "\n")
            guard let introIndex = lines.firstIndex(of: "Format your answer exactly like this example (here for \(count) options):"),
                  let outroIndex = lines.firstIndex(of: "Do not write an introduction line. Do not number or label the options.") else {
                T.expect(false, "example region markers missing")
                continue
            }

            let exampleLines = Array(lines[(introIndex + 1)..<outroIndex])
            let sentinelCount = exampleLines.filter { $0 == PromptBuilder.draftSentinel }.count
            let optionCount = exampleLines.filter { !$0.isEmpty && $0 != PromptBuilder.draftSentinel }.count
            T.eq(sentinelCount, count - 1)
            T.eq(optionCount, count)
        }
    }

    T.group("multi-draft system prompt: count 2 example remains unchanged") {
        let system = builder.multiDraftSystemPrompt(for: request(count: 2))
        let expectedSnippet = """
        Format your answer exactly like this example (here for 2 options):
        Yes, that works for me!
        ###
        Sounds great, see you then.
        Do not write an introduction line. Do not number or label the options.
        """
        T.expect(system.contains(expectedSnippet), "count=2 example changed: \(system)")
    }

    T.group("multi-draft system prompt: carries tone and modifiers") {
        let system = builder.multiDraftSystemPrompt(for: request(tone: .professional, modifiers: [.shorter, .addEmoji]))
        T.expect(system.contains(Tone.professional.instruction), "tone instruction missing")
        T.expect(system.contains(DraftModifier.shorter.instruction), "shorter modifier missing")
        T.expect(system.contains(DraftModifier.addEmoji.instruction), "emoji modifier missing")
    }

    T.group("multi-draft system prompt: modifier order preserved") {
        let system = builder.multiDraftSystemPrompt(for: request(modifiers: [.addEmoji, .shorter]))
        let emoji = system.range(of: DraftModifier.addEmoji.instruction)
        let shorter = system.range(of: DraftModifier.shorter.instruction)
        T.notNil(emoji)
        T.notNil(shorter)
        if let emoji, let shorter {
            T.expect(emoji.lowerBound < shorter.lowerBound, "modifiers should keep passed order")
        }
    }

    T.group("multi-draft user prompt: includes transcript and count") {
        let user = builder.multiDraftUserPrompt(for: request(text: "Want to grab dinner Friday?", count: 4))
        T.expect(user.contains("Them: Want to grab dinner Friday?"), "transcript missing: \(user)")
        T.expect(user.contains("Write 4 reply options"), "count missing: \(user)")
    }

    T.group("multi-draft user prompt: regeneration nonce asks for variation") {
        let user = builder.multiDraftUserPrompt(for: request(nonce: 2))
        T.expect(user.contains("variation 3"), "nonce hint missing: \(user)")
        let fresh = builder.multiDraftUserPrompt(for: request(nonce: 0))
        T.expect(!fresh.contains("variation"), "no hint on first generation")
    }

    T.group("sampling: gemma defaults match model-card guidance") {
        let base = SamplingParameters.gemmaDefault
        T.eq(base.temperature, 1.0)
        T.eq(base.topP, 0.95)
        T.eq(base.topK, 64)
        T.eq(SamplingParameters.gemmaMultiDraft.maxTokens, 320)
        T.eq(SamplingParameters.gemmaMultiDraft.repetitionPenalty, 1.05)
    }

    T.group("sampling: tone temperature overrides") {
        T.eq(Tone.professional.temperatureOverride, 0.7)
        T.eq(Tone.concise.temperatureOverride, 0.7)
        T.eq(Tone.firm.temperatureOverride, 0.85)
        for tone in [Tone.warm, .casual, .funny, .apologetic] {
            T.expect(tone.temperatureOverride == nil, "\(tone) should not override temperature")
        }
        let adjusted = SamplingParameters.gemmaDefault.adjusted(for: .firm)
        T.eq(adjusted.temperature, 0.85)
        T.eq(adjusted.topP, SamplingParameters.gemmaDefault.topP)
        T.eq(adjusted.maxTokens, SamplingParameters.gemmaDefault.maxTokens)
        T.eq(SamplingParameters.gemmaDefault.adjusted(for: .warm).temperature, 1.0)
    }

    T.group("thermal guard: caps output tokens under pressure") {
        T.eq(ThermalGuard.cappedMaxTokens(320, state: .nominal), 320)
        T.eq(ThermalGuard.cappedMaxTokens(320, state: .fair), 320)
        T.eq(ThermalGuard.cappedMaxTokens(320, state: .serious), 160)
        T.eq(ThermalGuard.cappedMaxTokens(320, state: .critical), 96)
        T.eq(ThermalGuard.cappedMaxTokens(50, state: .critical), 50)
    }

    T.group("model storage: essential-file verification") {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("replylocal-verify-\(UUID().uuidString)")
        let storage = ModelStorage(baseDirectory: base)
        defer { try? FileManager.default.removeItem(at: base) }

        T.expect(!storage.verifyEssentialFiles(for: .compact), "missing dir should fail")

        let dir = try storage.prepareDirectory(for: .compact)
        for name in ["config.json", "model.safetensors", "tokenizer.json"] {
            try Data().write(to: dir.appendingPathComponent(name))
        }
        T.expect(!storage.verifyEssentialFiles(for: .compact), "chat template still missing")

        try Data().write(to: dir.appendingPathComponent("tokenizer_config.json"))
        T.expect(storage.verifyEssentialFiles(for: .compact), "complete snapshot should verify")

        try FileManager.default.removeItem(at: dir.appendingPathComponent("model.safetensors"))
        T.expect(!storage.verifyEssentialFiles(for: .compact), "missing weights should fail")
    }

    T.group("modifiers: quick chips expose display metadata") {
        T.eq(DraftModifier.quickModifiers.count, 4)
        T.eq(DraftModifier.shorter.displayName, "Shorter")
        T.expect(!DraftModifier.addEmoji.systemImage.isEmpty)
    }
}
