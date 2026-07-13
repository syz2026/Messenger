import Foundation

/// Incremental variant of `DraftParser` for use on every streamed token
/// (audit F3). The naive approach — calling `DraftParser.segments(from:)` on
/// the whole accumulated output for every token — redoes O(n) string work
/// (line splitting, regex, cleaning) up to `maxTokens` times per generation.
///
/// Segment boundaries (sentinel lines, or the numbered-list fallback) are
/// always line-anchored, so a full re-parse is only needed when a token
/// introduces a new line. Tokens without a newline can only grow the
/// currently-open segment — with one exception: a `pendingBoundary`, armed
/// *only* by a full parse that confirms the last sentinel line has nothing
/// but whitespace after it, meaning the next non-whitespace character
/// really does start a brand-new segment rather than being a retroactive
/// clean-up of the segment that's already open (e.g. a closing smart quote
/// arriving in its own token). That's the one case where the cheap path is
/// allowed to open a new index — never speculatively, only once a real
/// parse has drawn the line.
public struct DraftStreamParser: Sendable {
    public enum Event: Equatable, Sendable {
        case started(index: Int)
        case delta(index: Int, text: String)
        case finished(index: Int, fullText: String)
    }

    private let parser: DraftParser
    private var raw = ""
    /// Number of segments started so far (== number of `.started` events emitted).
    private var started = 0
    /// Cleaned text last emitted (as a `.started` + `.delta`s) for each started index.
    private var emitted: [String] = []
    /// Raw text of the still-open (last) segment, kept in sync on every full
    /// re-parse and grown cheaply in between.
    private var openTail = ""
    /// Armed only by `reparse()`, when the raw buffer ends right after a
    /// completed sentinel line (nothing but whitespace follows it yet), the
    /// currently-open index is fully accounted for by `segments`, and there's
    /// room for another draft. Consumed (and disarmed) by the very next
    /// non-empty cheap token, which then — and only then — may start a new
    /// index locally. Any full re-parse recomputes this from scratch, so it
    /// never goes stale.
    private var pendingBoundary = false
    /// The authoritative text to close the currently-open index with, if/when
    /// `pendingBoundary` is consumed. Captured at arm time (directly from
    /// `segments`, not from `emitted`, which may be stale from a deferred
    /// retroactive clean-up) so the close is always correct even though the
    /// full re-parse that confirmed the boundary has long since returned.
    private var pendingBoundaryClosingText: String?

    public init(sentinel: String = PromptBuilder.draftSentinel, maxDrafts: Int) {
        self.parser = DraftParser(sentinel: sentinel, maxDrafts: maxDrafts)
    }

    // Precompiled once (audit F3's whole point — no per-token regex compiles).
    // These check ONLY the open tail's current line, so a small model typing
    // out a fallback header ("Option 2:", "2. ") token-by-token never has that
    // in-progress line's text streamed into a card as if it were draft content
    // (Task 10 fix 1). Two states per fallback shape: "still typing the marker,
    // nothing else on the line yet" (anchored end-to-end) and "the marker is
    // complete" (anchored at the start only, so it stays matched — and the
    // freeze stays armed — for the rest of that line, even once real content
    // follows the marker on the same line; the line's content still surfaces,
    // just one reparse later instead of character-by-character).
    private static let labeledHeaderInProgressRegex = try? NSRegularExpression(
        pattern: "^\\s*(?:\\*{1,2})?(option|draft|reply)\\s*\\d*\\s*$",
        options: [.caseInsensitive]
    )
    private static let labeledHeaderCompleteRegex = try? NSRegularExpression(
        pattern: "^\\s*(?:\\*{1,2})?(?:option|draft|reply)\\s*\\d+\\s*(?:\\*{1,2})?\\s*[:.)\\-]\\s*",
        options: [.caseInsensitive]
    )
    private static let numberedHeaderInProgressRegex = try? NSRegularExpression(pattern: "^\\s*\\d+[.)]?\\s*$")
    private static let numberedHeaderCompleteRegex = try? NSRegularExpression(pattern: "^\\s*\\d+[.)]\\s+")

    /// True when the LAST line of `tail` (the text since the previous
    /// newline) could be — or already is — a fallback list marker in
    /// progress. Bounded work: only the last line is ever examined, never the
    /// whole buffer.
    private func lastLineLooksLikeFallbackHeader(_ tail: String) -> Bool {
        let lastLine: Substring
        if let newline = tail.lastIndex(of: "\n") {
            lastLine = tail[tail.index(after: newline)...]
        } else {
            lastLine = tail[...]
        }
        guard !lastLine.isEmpty else { return false }
        let line = String(lastLine)
        let range = NSRange(location: 0, length: (line as NSString).length)
        func matchesAtStart(_ regex: NSRegularExpression?) -> Bool {
            guard let match = regex?.firstMatch(in: line, range: range) else { return false }
            return match.range.location == 0
        }
        return matchesAtStart(Self.labeledHeaderInProgressRegex)
            || matchesAtStart(Self.labeledHeaderCompleteRegex)
            || matchesAtStart(Self.numberedHeaderInProgressRegex)
            || matchesAtStart(Self.numberedHeaderCompleteRegex)
    }

    /// Feeds one streamed token, returning the events it produces.
    public mutating func ingest(_ token: String) -> [Event] {
        raw += token
        if token.contains("\n") || token.contains("\r") {
            return reparse()
        }
        openTail += token
        return cheapDelta()
    }

    /// Runs a final full parse over everything ingested and emits an
    /// authoritative `.finished` for every started index — including the
    /// currently-open one (which, by construction, is the only index that
    /// could still be missing a `.finished`), any segment discovered only in
    /// the final parse (started here first), and any over-eagerly-started
    /// index whose content the final parse deduped away (finished with `""`
    /// so nothing is ever left without a matching `.finished`).
    public mutating func finish() -> [Event] {
        var events: [Event] = []
        let finalSegments = parser.segments(from: raw)

        if started > 0 {
            let open = started - 1
            if open < finalSegments.count {
                events.append(.finished(index: open, fullText: finalSegments[open]))
            } else {
                events.append(.finished(index: open, fullText: ""))
            }
        }
        if started < finalSegments.count {
            for index in started..<finalSegments.count {
                events.append(.started(index: index))
                events.append(.finished(index: index, fullText: finalSegments[index]))
            }
        }
        started = max(started, finalSegments.count)
        pendingBoundary = false
        pendingBoundaryClosingText = nil
        return events
    }

    // MARK: - Full re-parse (newline-containing tokens)

    private mutating func reparse() -> [Event] {
        var events: [Event] = []
        let state = parser.splitState(from: raw)
        let segments = parser.cleanedSegments(from: state.segments)
        while started < segments.count {
            if started > 0 {
                events.append(.finished(index: started - 1, fullText: segments[started - 1]))
            }
            events.append(.started(index: started))
            emitted.append("")
            started += 1
        }
        openTail = state.openTail

        if started > 0, started <= segments.count {
            let open = started - 1
            let current = segments[open]
            if current.hasPrefix(emitted[open]) {
                let delta = String(current.dropFirst(emitted[open].count))
                // Same ambiguity freeze as the cheap path, applied to the
                // computed delta itself: before >=2 fallback headers are
                // confirmed, the single open segment IS the raw preamble+header
                // blob (that's unavoidable — we can't know it's a list yet), so
                // a full reparse's own diff can otherwise hand back a lump that
                // ends in a bare header. Leaving `emitted[open]` stale (instead
                // of advancing it) means the suppressed text is simply re-diffed
                // — and re-checked — on the next reparse, so nothing is lost.
                if !delta.isEmpty, !lastLineLooksLikeFallbackHeader(delta) {
                    events.append(.delta(index: open, text: delta))
                    emitted[open] = current
                }
            }
        }

        let tailEmpty = parser.clean(openTail).isEmpty
        if tailEmpty, started == segments.count, started < parser.maxDrafts {
            pendingBoundary = true
            pendingBoundaryClosingText = started > 0 ? segments[started - 1] : nil
        } else {
            pendingBoundary = false
            pendingBoundaryClosingText = nil
        }
        return events
    }

    // MARK: - Cheap update (newline-less tokens)

    /// Segment boundaries are line-anchored, so within a single line the only
    /// two things that can happen are: (a) the open segment keeps growing —
    /// including a non-prefix change from *retroactive cleaning* of that same
    /// segment (e.g. a closing smart quote arriving on its own), which is
    /// deliberately left for the next full parse / `finish()` to correct,
    /// never treated as a new segment — or (b) a real, `pendingBoundary`-armed
    /// sentinel boundary is being crossed, in which case the previously-open
    /// index is closed with its authoritative text and a new one starts.
    private mutating func cheapDelta() -> [Event] {
        let current = parser.clean(openTail)
        guard !current.isEmpty else { return [] }

        // Ambiguity freeze (Task 10 fix 1): the open tail's last line might
        // still turn into a fallback header ("Option 2:", "3. ") — or already
        // has. Emit nothing for it; the next newline-triggered `reparse()` (or
        // `finish()`) will supply the correct text once the ambiguity is
        // resolved. This must run before the `pendingBoundary` branch too — a
        // boundary can legitimately be consumed right into the start of
        // another header-looking line (e.g. an empty reply immediately
        // followed by the next label), and that must not leak either.
        guard !lastLineLooksLikeFallbackHeader(openTail) else { return [] }

        if pendingBoundary {
            pendingBoundary = false
            var events: [Event] = []
            if started > 0 {
                events.append(.finished(index: started - 1, fullText: pendingBoundaryClosingText ?? emitted[started - 1]))
            }
            pendingBoundaryClosingText = nil
            let open = started
            events.append(.started(index: open))
            emitted.append(current)
            started += 1
            events.append(.delta(index: open, text: current))
            return events
        }

        guard started > 0 else { return [] }
        let open = started - 1
        guard current.hasPrefix(emitted[open]) else { return [] }
        let delta = String(current.dropFirst(emitted[open].count))
        guard !delta.isEmpty else { return [] }
        emitted[open] = current
        return [.delta(index: open, text: delta)]
    }
}
