import Foundation
import ReplyLocalCore

// Coverage for the incremental multi-draft stream parser (audit F3): every
// test drives `DraftStreamParser` token-by-token and checks the result
// against a full `DraftParser` parse of the same text, joined.

private struct StreamResult {
    var ingestEvents: [DraftStreamParser.Event]
    var finishEvents: [DraftStreamParser.Event]
    var joined: String

    var allEvents: [DraftStreamParser.Event] { ingestEvents + finishEvents }
}

private func runStream(_ tokens: [String], maxDrafts: Int, sentinel: String = PromptBuilder.draftSentinel) -> StreamResult {
    var parser = DraftStreamParser(sentinel: sentinel, maxDrafts: maxDrafts)
    var ingestEvents: [DraftStreamParser.Event] = []
    var joined = ""
    for token in tokens {
        joined += token
        ingestEvents += parser.ingest(token)
    }
    let finishEvents = parser.finish()
    return StreamResult(ingestEvents: ingestEvents, finishEvents: finishEvents, joined: joined)
}

/// Concatenated `.delta` text per index, in emission order.
private func concatenatedDeltas(_ result: StreamResult) -> [Int: String] {
    var deltas: [Int: String] = [:]
    for event in result.allEvents {
        if case .delta(let index, let text) = event {
            deltas[index, default: ""] += text
        }
    }
    return deltas
}

/// Asserts the core contract for any token stream, regardless of chunking:
/// - every started index receives **exactly one** `.finished`
/// - no `.delta`/`.finished` ever references an index that was never started
/// - the non-empty finished texts, in index order, equal a full
///   `DraftParser` parse of the same joined input (the required equivalence
///   invariant — over-started indices that the final parse dedupes away are
///   finished with `""` and correctly excluded here)
///
/// Returns the set of started indices, so callers can additionally assert
/// there's no phantom/extra index for scenarios where none is expected.
@discardableResult
private func assertInvariants(_ result: StreamResult, maxDrafts: Int, sentinel: String = PromptBuilder.draftSentinel,
                               _ message: String = "") -> Set<Int> {
    var startedIndices = Set<Int>()
    var finishedCount: [Int: Int] = [:]
    var finishedText: [Int: String] = [:]
    for event in result.allEvents {
        switch event {
        case .started(let index):
            T.expect(!startedIndices.contains(index), "index \(index) started twice. \(message)")
            startedIndices.insert(index)
        case .delta(let index, _):
            T.expect(startedIndices.contains(index), "delta for never-started index \(index). \(message)")
        case .finished(let index, let text):
            T.expect(startedIndices.contains(index), "finished for never-started index \(index). \(message)")
            finishedCount[index, default: 0] += 1
            finishedText[index] = text
        }
    }
    for index in startedIndices {
        T.eq(finishedCount[index] ?? 0, 1, "index \(index) should receive exactly one .finished. \(message)")
    }

    let expected = DraftParser(sentinel: sentinel, maxDrafts: maxDrafts).segments(from: result.joined)
    let nonEmptyFinals = startedIndices.sorted().compactMap { finishedText[$0] }.filter { !$0.isEmpty }
    T.eq(nonEmptyFinals, expected, "non-empty finished texts (in index order) should equal a full parse. \(message)")
    return startedIndices
}

func runDraftStreamParserTests() {
    T.group("stream parser: plain 3-draft sentinel output matches full parse") {
        let tokens = ["Sure, ", "sounds good", "!\n", "###\n", "Can't ", "wait", "!\n", "###\n", "Works ", "for me", "."]
        assertInvariants(runStream(tokens, maxDrafts: 3), maxDrafts: 3)
    }

    T.group("stream parser: delta integrity — no retroactive cleaning means deltas concatenate to the final text") {
        let tokens = ["Sure, ", "sounds good", "!\n", "###\n", "Can't ", "wait", "!\n", "###\n", "Works ", "for me", "."]
        let result = runStream(tokens, maxDrafts: 3)
        assertInvariants(result, maxDrafts: 3)
        let expected = DraftParser(maxDrafts: 3).segments(from: result.joined)
        let deltas = concatenatedDeltas(result)
        for (index, text) in expected.enumerated() {
            T.eq(deltas[index] ?? "", text, "concatenated deltas for index \(index) should equal the final text")
        }
    }

    T.group("stream parser: sentinel split across tokens") {
        let tokens = ["Reply one\n", "##", "#\n", "Reply two"]
        assertInvariants(runStream(tokens, maxDrafts: 2), maxDrafts: 2)
    }

    T.group("stream parser: CRLF line endings") {
        let tokens = ["First reply", "\r\n", "###", "\r\n", "Second ", "reply"]
        assertInvariants(runStream(tokens, maxDrafts: 2), maxDrafts: 2)
    }

    T.group("stream parser: numbered-list fallback with no sentinels") {
        let tokens = ["1. First", " reply\n", "2. Second", " reply\n", "3. Third", " reply"]
        let started = assertInvariants(runStream(tokens, maxDrafts: 3), maxDrafts: 3)
        T.eq(started, Set([0, 1, 2]))
    }

    T.group("stream parser: duplicate segment causes a mid-stream dedupe dip") {
        let tokens = ["a\n", "###\n", "a\n", "###\n", "b"]
        let result = runStream(tokens, maxDrafts: 2)
        let started = assertInvariants(result, maxDrafts: 2)
        T.eq(started, Set([0, 1]))
        let expected = DraftParser(maxDrafts: 2).segments(from: result.joined)
        T.eq(expected, ["a", "b"], "sanity: dedupe should collapse the repeated 'a'")
    }

    T.group("stream parser: output exceeding maxDrafts caps like the full parser") {
        let tokens = ["a\n", "###\n", "b\n", "###\n", "c\n", "###\n", "d"]
        let result = runStream(tokens, maxDrafts: 2)
        let started = assertInvariants(result, maxDrafts: 2)
        T.eq(started, Set([0, 1]), "the cap should stop the cheap path from ever starting a 3rd index")
    }

    T.group("stream parser: empty and whitespace-only segments are dropped") {
        let tokens = ["\n", "###\n", "Real reply\n", "###\n", "   ", "\n"]
        let result = runStream(tokens, maxDrafts: 4)
        assertInvariants(result, maxDrafts: 4)
        let expected = DraftParser(maxDrafts: 4).segments(from: result.joined)
        T.eq(expected, ["Real reply"], "sanity: blank segments should be filtered")
    }

    T.group("stream parser: smart-quote wrapping is stripped (sentinel-delimited)") {
        let tokens = ["\u{201C}Hello ", "there\u{201D}\n", "###\n", "\u{2018}On my ", "way\u{2019}"]
        let result = runStream(tokens, maxDrafts: 2)
        assertInvariants(result, maxDrafts: 2)
        let expected = DraftParser(maxDrafts: 2).segments(from: result.joined)
        T.eq(expected, ["Hello there", "On my way"], "sanity: smart quotes should be stripped")
    }

    T.group("stream parser: single empty stream yields nothing") {
        let result = runStream([], maxDrafts: 3)
        T.expect(result.allEvents.isEmpty, "no tokens, no drafts — finish() on empty raw should emit nothing")
    }

    T.group("stream parser: char-by-char vs. word-by-word chunking converge to the same result") {
        let full = "One\n###\nTwo\n###\nThree"
        let charTokens = full.map { String($0) }
        let wordTokens = ["One\n", "###\n", "Two\n", "###\n", "Three"]
        assertInvariants(runStream(charTokens, maxDrafts: 3), maxDrafts: 3, "char-chunked")
        assertInvariants(runStream(wordTokens, maxDrafts: 3), maxDrafts: 3, "word-chunked")
    }

    // MARK: - Adversarial cases (reviewer-required regression coverage)

    T.group("stream parser: (a) retroactive smart-quote cleaning never opens a phantom index") {
        // The closing curly quote only arrives in the second token, so the
        // cleaned open-segment text goes "\u{201C}Hello" -> "Hello there" —
        // a non-prefix change with NO real sentinel boundary crossed. This
        // must never be mistaken for a new segment.
        let tokens = ["\u{201C}Hello ", "there\u{201D}"]
        let result = runStream(tokens, maxDrafts: 2)
        let started = assertInvariants(result, maxDrafts: 2)
        T.eq(started, Set([0]), "only index 0 should ever exist — no phantom index 1")
        let expected = DraftParser(maxDrafts: 2).segments(from: result.joined)
        T.eq(expected, ["Hello there"])
    }

    T.group("stream parser: (b) a legitimately-started duplicate gets reconciled to finished(\"\")") {
        // Index 1 starts on a real, parser-confirmed sentinel boundary — but
        // once the stream ends, the final parse dedupes it against index 0.
        let tokens = ["Sounds good\n", "###\n", "Sounds good"]
        let result = runStream(tokens, maxDrafts: 2)
        let started = assertInvariants(result, maxDrafts: 2)
        T.eq(started, Set([0, 1]), "index 1 should have been started at the sentinel boundary")

        var finishedOne: String?
        for event in result.allEvents {
            if case .finished(1, let text) = event { finishedOne = text }
        }
        T.eq(finishedOne, "", "the deduped-away index should be reconciled with an empty finished text")

        let expected = DraftParser(maxDrafts: 2).segments(from: result.joined)
        T.eq(expected, ["Sounds good"])
    }

    T.group("stream parser: (c) boundary split across tokens streams index 1 via the cheap path") {
        let tokens = ["draft one\n", "##", "#\n", "draft two"]
        var parser = DraftStreamParser(maxDrafts: 2)
        var ingestEvents: [DraftStreamParser.Event] = []
        var joined = ""
        for token in tokens {
            joined += token
            ingestEvents += parser.ingest(token)
        }
        let sawDeltaForIndex1BeforeFinish = ingestEvents.contains {
            if case .delta(1, _) = $0 { return true }
            return false
        }
        T.expect(sawDeltaForIndex1BeforeFinish, "index 1's text should stream incrementally before finish()")

        let finishEvents = parser.finish()
        let result = StreamResult(ingestEvents: ingestEvents, finishEvents: finishEvents, joined: joined)
        let started = assertInvariants(result, maxDrafts: 2)
        T.eq(started, Set([0, 1]))
        let expected = DraftParser(maxDrafts: 2).segments(from: joined)
        T.eq(expected, ["draft one", "draft two"])
    }

    T.group("stream parser: (d) trailing sentinel with nothing after yields one draft, no orphan") {
        let tokens = ["a\n", "###\n"]
        let result = runStream(tokens, maxDrafts: 2)
        let started = assertInvariants(result, maxDrafts: 2)
        // pendingBoundary may or may not have armed for a never-consumed
        // index 1 — either way, `assertInvariants` already guarantees every
        // *started* index got exactly one `.finished`, so there is no
        // started-without-finished orphan regardless of which happened.
        T.expect(started == Set([0]) || started == Set([0, 1]), "unexpected started set: \(started)")
        let expected = DraftParser(maxDrafts: 2).segments(from: result.joined)
        T.eq(expected, ["a"], "sanity: only one real draft")
    }

    T.group("stream parser: (f) exact Task 6 transcript (labeled-list fallback) yields 3 final drafts") {
        // The live finding that motivated Task 8: Gemma 3 1B ignored the ###
        // sentinel and printed a preamble + "Option N:" labeled list. Fed here
        // as ~8 chunky tokens (no newline-bearing token lands mid-header) to
        // confirm the labeled-list fallback flows through the stream parser
        // and the final result matches a full parse: exactly 3 drafts.
        let tokens = [
            "Here are three distinct reply options, ",
            "in the same language as the text message:\n\n",
            "Option 1: \u{201C}That sounds lovely! I\u{2019}d love to. ",
            "Let me check my schedule.\u{201D}\n\n",
            "Option 2: \u{201C}Absolutely! Looking forward to it. ",
            "\u{1F60A}\u{201D}\n\n",
            "Option 3: \"Sounds good \u{2013} let\u{2019}s do it! ",
            "I'm free.\u{201D}"
        ]
        let result = runStream(tokens, maxDrafts: 3)
        assertInvariants(result, maxDrafts: 3)
        let expected = DraftParser(maxDrafts: 3).segments(from: result.joined)
        T.eq(expected.count, 3, "the labeled-list fallback should split the merged transcript into 3 drafts")
        T.eq(expected, [
            "That sounds lovely! I\u{2019}d love to. Let me check my schedule.",
            "Absolutely! Looking forward to it. \u{1F60A}",
            "\"Sounds good \u{2013} let\u{2019}s do it! I'm free.\u{201D}"
        ])

        var finalTexts: [Int: String] = [:]
        for event in result.allEvents {
            if case .finished(let index, let text) = event, !text.isEmpty {
                finalTexts[index] = text
            }
        }
        T.eq(finalTexts.count, 3, "3 non-empty finished drafts expected")
    }

    T.group("stream parser: (e) CRLF interacts correctly with pendingBoundary detection") {
        let tokens = ["First reply", "\r\n", "###", "\r\n", "Second ", "reply"]
        let result = runStream(tokens, maxDrafts: 2)
        let started = assertInvariants(result, maxDrafts: 2)
        T.eq(started, Set([0, 1]))
        let expected = DraftParser(maxDrafts: 2).segments(from: result.joined)
        T.eq(expected, ["First reply", "Second reply"])
    }

    // MARK: - Task 10 fix 1: strategy-aware splitting + ambiguity freeze
    //
    // Motivating bug (fresh-eyes audit): DraftStreamParser.reparse() derived
    // openTail via a sentinel-only split, so while the model is mid-way through
    // emitting a labeled/numbered fallback list, the cheap path streamed the
    // preamble and the raw "Option N:" header text straight into card deltas —
    // self-correcting only once `finish()`/the next full reparse ran. Fine-grained
    // (word-ish) tokenization is what actually exposes this: chunky tokens that
    // happen to land on line boundaries can accidentally dodge the bug.

    /// Splits `text` into alternating whitespace-run / non-whitespace-run tokens
    /// — i.e. word-ish chunks with every run of newlines/spaces as its own
    /// separate token. This is deliberately finer-grained than the 8 chunky
    /// tokens in test (f) above: a header like "Option 2:" arrives as several
    /// separate non-newline tokens ("Option", " ", "2:"), so any cheap-path
    /// leak of in-progress header text would show up as a `.delta`.
    func fineGrainedTokens(_ text: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var currentIsSpace: Bool?
        for ch in text {
            let isSpace = ch == " " || ch == "\n" || ch == "\t" || ch == "\r"
            if currentIsSpace == nil || currentIsSpace == isSpace {
                current.append(ch)
            } else {
                tokens.append(current)
                current = String(ch)
            }
            currentIsSpace = isSpace
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }

    /// All `.delta` events, in emission order, alongside the index they targeted.
    func allDeltas(_ result: StreamResult) -> [(index: Int, text: String)] {
        result.allEvents.compactMap {
            if case .delta(let index, let text) = $0 { return (index, text) }
            return nil
        }
    }

    T.group("stream parser: (g) fine-grained Task 6 transcript never leaks header/preamble text into a delta") {
        let full = "Here are three distinct reply options, in the same language as the text message:\n" +
            "\n" +
            "Option 1: \u{201C}That sounds lovely! I\u{2019}d love to. Let me check my schedule.\u{201D}\n" +
            "\n" +
            "Option 2: \u{201C}Absolutely! Looking forward to it. \u{1F60A}\u{201D}\n" +
            "\n" +
            "Option 3: \"Sounds good \u{2013} let\u{2019}s do it! I'm free.\u{201D}"
        let tokens = fineGrainedTokens(full)
        T.expect(tokens.count > 20, "sanity: tokenization should be much finer than the 8 chunky tokens in test (f)")

        let result = runStream(tokens, maxDrafts: 3)
        assertInvariants(result, maxDrafts: 3)

        let expected = DraftParser(maxDrafts: 3).segments(from: result.joined)
        T.eq(expected.count, 3, "sanity: full parse should still find exactly 3 drafts")

        let deltas = allDeltas(result)
        // (a): the required bar is "after the first reparse that sees >=2
        // headers, no subsequent delta for ANY index contains 'Option' or the
        // preamble" — proxied here by the 2nd `.started` event, since a real
        // second index can only ever be started once the fallback strategy has
        // recognized >=2 headers.
        var secondIndexStarted = false
        for event in result.ingestEvents {
            if case .started(let index) = event, index >= 1 { secondIndexStarted = true }
            if secondIndexStarted, case .delta(_, let text) = event {
                T.expect(!text.localizedCaseInsensitiveContains("option"),
                          "delta after 2nd header confirmed must never contain 'Option': \(text.debugDescription)")
                T.expect(!text.contains("distinct reply options"),
                          "delta after 2nd header confirmed must never contain preamble text: \(text.debugDescription)")
            }
        }
        // (b), globally: no delta ever equals or contains a bare header string.
        // (Unlike the "option"/preamble check above, this one is NOT scoped to
        // after the 2nd header: even the very first "Option 1:" must never
        // appear verbatim in a delta, whether the leak would come from the
        // cheap path or from a full reparse's own diff against the still-open
        // preamble segment.)
        for (_, text) in deltas {
            for header in ["Option 1:", "Option 2:", "Option 3:"] {
                T.expect(!text.contains(header), "delta must never contain a bare header '\(header)': \(text.debugDescription)")
            }
        }
        // (c): concatenated per-index deltas + finished text must still be
        // consistent with the full parse (the existing equivalence invariant,
        // already re-checked by assertInvariants above; restated for clarity).
        T.eq(expected, [
            "That sounds lovely! I\u{2019}d love to. Let me check my schedule.",
            "Absolutely! Looking forward to it. \u{1F60A}",
            "\"Sounds good \u{2013} let\u{2019}s do it! I'm free.\u{201D}"
        ])
    }

    T.group("stream parser: (h) fine-grained numbered-list transcript never leaks marker text into a delta") {
        let full = "1. Sure, that works for me — see you then!\n" +
            "2. Sounds great, looking forward to it.\n" +
            "3. Can't wait, thanks for setting this up."
        let tokens = fineGrainedTokens(full)
        T.expect(tokens.count > 20, "sanity: tokenization should be much finer than typical chunky tests")

        let result = runStream(tokens, maxDrafts: 3)
        assertInvariants(result, maxDrafts: 3)

        let expected = DraftParser(maxDrafts: 3).segments(from: result.joined)
        T.eq(expected, [
            "Sure, that works for me — see you then!",
            "Sounds great, looking forward to it.",
            "Can't wait, thanks for setting this up."
        ])

        let deltas = allDeltas(result)
        for (_, text) in deltas {
            for marker in ["1.", "2.", "3."] {
                T.expect(!text.contains(marker),
                          "delta must never carry a bare numbered-list marker '\(marker)': \(text.debugDescription)")
            }
        }
    }
}
