import Foundation
import ReplyLocalCore

// Ported from the iOS MVP's XCTest suite (DraftParserTests, 12 cases).
func runDraftParserTests() {
    let parser = DraftParser()

    T.group("draft parser: splits on sentinel") {
        let raw = "Sure, sounds good!\n###\nCan't wait!\n###\nWorks for me."
        T.eq(parser.segments(from: raw), ["Sure, sounds good!", "Can't wait!", "Works for me."])
    }

    T.group("draft parser: strips numbering, bullets, and quotes") {
        let raw = "1. Hey there\n###\n- \"On my way\"\n###\nOption 3: See you soon"
        T.eq(parser.segments(from: raw), ["Hey there", "On my way", "See you soon"])
    }

    T.group("draft parser: deduplicates case-insensitively") {
        let raw = "Sounds good\n###\nsounds good\n###\nSee you"
        T.eq(parser.segments(from: raw), ["Sounds good", "See you"])
    }

    T.group("draft parser: falls back to numbered list without sentinel") {
        let raw = "1. First reply\n2. Second reply\n3. Third reply"
        T.eq(parser.segments(from: raw), ["First reply", "Second reply", "Third reply"])
    }

    T.group("draft parser: handles partial streaming output") {
        let raw = "All good!\n###\nTalkin"
        T.eq(parser.segments(from: raw), ["All good!", "Talkin"])
    }

    T.group("draft parser: caps at maxDrafts") {
        let limited = DraftParser(maxDrafts: 2)
        T.eq(limited.segments(from: "a\n###\nb\n###\nc\n###\nd"), ["a", "b"])
    }

    T.group("draft parser: ignores empty segments") {
        T.eq(parser.segments(from: "\n###\nReal reply\n###\n   \n"), ["Real reply"])
    }

    T.group("draft parser: sentinel-only input yields no drafts") {
        T.eq(parser.segments(from: "###\n###\n###"), [])
    }

    T.group("draft parser: long hash run treated as sentinel") {
        T.eq(parser.segments(from: "First\n######\nSecond"), ["First", "Second"])
    }

    T.group("draft parser: CRLF input normalized") {
        T.eq(parser.segments(from: "a\r\n###\r\nb"), ["a", "b"])
    }

    T.group("draft parser: strips smart quotes") {
        let raw = "\u{201C}Hello there\u{201D}\n###\n\u{2018}On my way\u{2019}"
        T.eq(parser.segments(from: raw), ["Hello there", "On my way"])
    }

    T.group("draft parser: dedupe applies before maxDrafts cap") {
        let limited = DraftParser(maxDrafts: 2)
        T.eq(limited.segments(from: "a\n###\na\n###\nb\n###\nc"), ["a", "b"])
    }

    // MARK: - Labeled-list fallback (Task 8, live finding from Task 6 smoke)

    T.group("draft parser: labeled-list fallback matches the exact observed transcript") {
        // Verbatim transcript from the Task 6 live smoke test (Gemma 3 1B ignoring
        // the sentinel). Note option 3's quotes are mismatched in the real output
        // (straight open, curly close) — clean()'s quote-stripping intentionally
        // only strips *matching* quote pairs, so that one is expected to keep them.
        let raw = "Here are three distinct reply options, in the same language as the text message:\n" +
            "\n" +
            "Option 1: \u{201C}That sounds lovely! I\u{2019}d love to. Let me check my schedule.\u{201D}\n" +
            "\n" +
            "Option 2: \u{201C}Absolutely! Looking forward to it. \u{1F60A}\u{201D}\n" +
            "\n" +
            "Option 3: \"Sounds good \u{2013} let\u{2019}s do it! I'm free.\u{201D}"
        T.eq(parser.segments(from: raw), [
            "That sounds lovely! I\u{2019}d love to. Let me check my schedule.",
            "Absolutely! Looking forward to it. \u{1F60A}",
            "\"Sounds good \u{2013} let\u{2019}s do it! I'm free.\u{201D}"
        ])
    }

    T.group("draft parser: labeled-list fallback strips bold markdown headers") {
        let raw = "**Option 1:** Sounds good to me!\n\n**Option 2:** Let's do it."
        T.eq(parser.segments(from: raw), ["Sounds good to me!", "Let's do it."])
    }

    T.group("draft parser: labeled-list fallback handles Reply N) and Draft N - shapes") {
        let raw = "Reply 1) On my way\nReply 2) See you soon\nDraft 3 - Sounds good"
        T.eq(parser.segments(from: raw), ["On my way", "See you soon", "Sounds good"])
    }

    T.group("draft parser: numbered list preferred over labeled list when it yields more segments") {
        // Both fallbacks would activate here (4 numbered matches vs. 2 labeled
        // matches) — the numbered split should win since it yields more segments.
        let raw = "1. First\n2. Second\n3. Third\n4. Fourth\nOption 1: A\nOption 2: B"
        let result = parser.segments(from: raw)
        T.eq(result.count, 4, "the numbered fallback (4 segments) should win over the labeled fallback (2 segments)")
        T.eq(Array(result.prefix(3)), ["First", "Second", "Third"])
    }

    T.group("draft parser: sentinel-compliant output is unaffected by the labeled-list fallback") {
        let raw = "Option one thoughts.\n###\nOption two thoughts.\n###\nOption three thoughts."
        T.eq(parser.segments(from: raw), ["Option one thoughts.", "Option two thoughts.", "Option three thoughts."])
    }

    T.group("draft parser: labeled-list fallback when sentinel yields one effective segment from multiple raw parts") {
        // Sentinel split produces two raw parts (leading empty + merged body) but only
        // one effective cleaned segment; labeled fallback should still win.
        let raw = "###\nOption 1: First\nOption 2: Second"
        T.eq(parser.segments(from: raw), ["First", "Second"])
    }

    T.group("draft parser: labeled-list fallback strips trailing sentinel from parts") {
        let raw = "###\nOption 1: First\nOption 2: Second\n###"
        T.eq(parser.segments(from: raw), ["First", "Second"])
    }

    T.group("draft parser: labeled-list fallback with one empty item avoids label leakage") {
        let raw = "###\nOption 1:\nOption 2: Second"
        T.eq(parser.segments(from: raw), ["Second"])
    }
}
