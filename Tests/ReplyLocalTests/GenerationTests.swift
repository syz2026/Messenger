import Foundation
import ReplyLocalCore

private func sampleContext(latest: String = "Are we still on for dinner?") -> ConversationContext {
    let convo = Conversation(id: 1, guid: "g", chatIdentifier: "+15551234567",
                             participants: [Participant(handle: "+15551234567")])
    let turns = [
        ChatMessage(id: 1, text: "Hey!", date: Date(timeIntervalSince1970: 1), direction: .incoming, senderHandle: "+15551234567"),
        ChatMessage(id: 2, text: latest, date: Date(timeIntervalSince1970: 2), direction: .incoming, senderHandle: "+15551234567"),
    ]
    return ConversationContext(conversation: convo, turns: turns)
}

func runGenerationTests() {
    let generator = MockReplyGenerator(tokenDelayNanos: 0)

    T.group("mock: produces requested number of distinct drafts (FR-8)") {
        let request = DraftRequest(context: sampleContext(), tone: .casual, count: 3)
        let result = T.awaitResult { @Sendable in
            do { return .success(try await generator.generateDrafts(request)) }
            catch { return .failure(error) }
        }
        switch result {
        case .success(let drafts):
            T.eq(drafts.count, 3)
            T.expect(drafts.allSatisfy { !$0.text.isEmpty }, "no empty drafts")
            T.expect(Set(drafts.map(\.text)).count == drafts.count, "drafts should be distinct")
        case .failure(let error):
            T.expect(false, "generation failed: \(error)")
        }
    }

    T.group("mock: tones are distinguishable (FR-9)") {
        let pro = MockReplyGenerator.text(for: DraftRequest(context: sampleContext(), tone: .professional), variant: 0)
        let casual = MockReplyGenerator.text(for: DraftRequest(context: sampleContext(), tone: .casual), variant: 0)
        T.expect(pro != casual, "professional and casual should differ")
        T.expect(pro.contains("Thank") || pro.contains("Appreciate") || pro.contains("Noted"),
                 "professional opener expected, got: \(pro)")
    }

    T.group("mock: regenerate yields non-identical alternatives (FR-11)") {
        let base = DraftRequest(context: sampleContext(), tone: .warm, count: 2, regenerationNonce: 0)
        let regen = DraftRequest(context: sampleContext(), tone: .warm, count: 2, regenerationNonce: 1)
        let a = MockReplyGenerator.text(for: base, variant: 0)
        let b = MockReplyGenerator.text(for: regen, variant: 0)
        T.expect(a != b, "regeneration should change output: \(a) vs \(b)")
    }

    T.group("mock: question vs statement handling + modifiers") {
        let question = MockReplyGenerator.text(for: DraftRequest(context: sampleContext(latest: "Can you make it?"), tone: .concise), variant: 0)
        let statement = MockReplyGenerator.text(for: DraftRequest(context: sampleContext(latest: "See you soon."), tone: .concise), variant: 0)
        T.expect(!question.isEmpty && !statement.isEmpty)
        let emoji = MockReplyGenerator.text(for: DraftRequest(context: sampleContext(), tone: .casual, modifiers: [.addEmoji]), variant: 0)
        T.expect(emoji.unicodeScalars.contains { $0.properties.isEmoji }, "addEmoji should add an emoji")
        let translated = MockReplyGenerator.text(for: DraftRequest(context: sampleContext(), tone: .warm, modifiers: [.translate("Spanish")], targetLanguage: "Spanish"), variant: 0)
        T.expect(translated.contains("[Spanish]"), "translation marker expected")
    }

    T.group("mock: negative regenerationNonce does not crash (regression)") {
        let request = DraftRequest(context: sampleContext(), tone: .casual, count: 2, regenerationNonce: -7)
        // Direct call would have trapped on negative modulo before the fix.
        T.expect(!MockReplyGenerator.text(for: request, variant: 0).isEmpty)
        let result = T.awaitResult { @Sendable in
            do { return .success(try await generator.generateDrafts(request)) }
            catch { return .failure(error) }
        }
        if case .success(let drafts) = result { T.eq(drafts.count, 2) }
        else { T.expect(false, "negative nonce should not crash") }
    }

    T.group("prompt builder: negative maxTurns does not crash (regression)") {
        let builder = PromptBuilder(maxTurns: -3)
        let user = builder.userPrompt(for: DraftRequest(context: sampleContext(), tone: .warm))
        T.expect(!user.isEmpty)
    }

    T.group("prompt builder: attribution + tone + latest inbound (FR-6/FR-9)") {
        let builder = PromptBuilder()
        let request = DraftRequest(context: sampleContext(), tone: .professional)
        let system = builder.systemPrompt(for: request)
        let user = builder.userPrompt(for: request)
        T.expect(system.contains("professional"), "system prompt carries tone")
        T.expect(system.contains("Output ONLY the reply"), "system prompt constrains output")
        T.expect(user.contains("Them: Are we still on for dinner?"), "transcript attributes sender + includes latest")
        T.expect(user.contains("You: ") == false || user.contains("Them: Hey!"), "transcript present")
    }

    T.group("prompt builder: group uses participant names") {
        let convo = Conversation(id: 2, guid: "g2", chatIdentifier: "chat", displayName: "Trip",
                                 participants: [Participant(handle: "+1", displayName: "Sam"),
                                                Participant(handle: "+2", displayName: "Dana")])
        let turns = [ChatMessage(id: 1, text: "Who's driving?", date: Date(), direction: .incoming, senderHandle: "+1")]
        let ctx = ConversationContext(conversation: convo, turns: turns)
        let user = PromptBuilder().userPrompt(for: DraftRequest(context: ctx, tone: .casual))
        T.expect(user.contains("Sam: Who's driving?"), "group transcript should use participant name")
    }
}
