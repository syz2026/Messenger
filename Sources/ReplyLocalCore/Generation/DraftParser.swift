import Foundation

/// Splits raw model output into clean reply drafts. Works on partial output too,
/// so it can be called on every streamed chunk to update cards live (FR-11).
public struct DraftParser: Sendable {
    /// Which split won for a given input: the sentinel path, or one of the two
    /// small-model fallbacks. `DraftStreamParser` needs this (via `splitState`)
    /// to compute a strategy-correct open tail instead of always assuming the
    /// sentinel split, which is the root cause of Task 10's stream-garbling bug.
    internal enum Strategy: Sendable {
        case sentinel
        case numbered
        case labeled
    }

    public var sentinel: String
    public var maxDrafts: Int

    public init(sentinel: String = PromptBuilder.draftSentinel, maxDrafts: Int = 4) {
        self.sentinel = sentinel
        self.maxDrafts = maxDrafts
    }

    // Compiled once. These were previously recompiled for every part on every
    // streamed chunk (quadratic main-thread work during generation).
    private static let numberedListRegex = try? NSRegularExpression(pattern: "(?m)^\\s*\\d+[.)]\\s+")
    // Matches header lines like "Option 1:", "**Draft 2:**", "Reply 3)" — the
    // fallback for small models that ignore the sentinel and label a list
    // instead (live finding, Task 6 smoke test on Gemma 3 1B).
    private static let labeledListRegex = try? NSRegularExpression(
        pattern: "(?m)^\\s*(?:\\*{1,2})?(?:option|draft|reply)\\s*\\d+\\s*(?:\\*{1,2})?\\s*[:.)\\-]\\s*",
        options: [.caseInsensitive]
    )
    private static let leadingMarkerRegexes: [NSRegularExpression] = [
        "^\\s*\\d+[.)]\\s+",
        "^\\s*[-*•]\\s+",
        "^\\s*(?:\\*{1,2})?(option|draft|reply)\\s*\\d*\\s*(?:\\*{1,2})?\\s*[:.)\\-]\\s*(?:\\*{1,2})?\\s*"
    ].compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    public func segments(from raw: String) -> [String] {
        cleanedSegments(from: splitState(from: raw).segments)
    }

    /// Exposed (module-internal) so `DraftStreamParser` can clean the parts
    /// from an already-computed `splitState` without recomputing the split.
    internal func cleanedSegments(from parts: [String]) -> [String] {
        var cleaned: [String] = []
        var seen = Set<String>()
        for part in parts {
            let value = clean(part)
            guard !value.isEmpty else { continue }
            let key = value.lowercased()
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            cleaned.append(value)
            if cleaned.count == maxDrafts { break }
        }
        return cleaned
    }

    /// The same winning split `segments(from:)` makes, plus the strategy that
    /// won and the raw (uncleaned) text of the still-open trailing segment
    /// under THAT strategy — header-stripped for the two fallbacks, so
    /// `DraftStreamParser` never has to treat a fallback header as if it were
    /// ordinary draft content. Used only by the stream parser; the public
    /// `segments(from:)` behavior is unchanged (it just delegates here).
    internal func splitState(from raw: String) -> (segments: [String], openTail: String, strategy: Strategy) {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
        var parts = splitOnSentinel(normalized)
        var strategy: Strategy = .sentinel

        // Fallback: the model ignored the sentinel but produced a numbered or
        // labeled list instead. Prefer whichever yields more segments; ties
        // favor the numbered list (the more established fallback).
        let sentinelEffectiveCount = parts.filter({ !clean($0).isEmpty }).count
        if sentinelEffectiveCount <= 1 {
            let numbered = splitNumberedList(normalized)
            let labeled = splitLabeledList(normalized)
            let numberedWins = numbered.count >= labeled.count
            let best = numberedWins ? numbered : labeled
            if best.count > 1 {
                parts = stripSentinelLines(from: best)
                strategy = numberedWins ? .numbered : .labeled
            }
        }

        let tail: String
        switch strategy {
        case .sentinel:
            tail = parts.last ?? normalized
        case .numbered, .labeled:
            let lastPart = parts.last ?? normalized
            tail = stripSentinelLines(from: stripHeaderPrefix(lastPart, strategy: strategy))
        }
        return (parts, tail, strategy)
    }

    /// Drops sentinel-only lines from fallback split parts. Safe when the
    /// fallback won because sentinel parsing failed to yield multiple drafts.
    private func stripSentinelLines(from parts: [String]) -> [String] {
        parts.map { stripSentinelLines(from: $0) }
    }

    private func stripSentinelLines(from part: String) -> String {
        let token = sentinel.trimmingCharacters(in: .whitespaces)
        return part.components(separatedBy: "\n")
            .filter { !isSentinelLine($0.trimmingCharacters(in: .whitespaces), token: token) }
            .joined(separator: "\n")
    }

    /// Removes the leading fallback-header match (e.g. "2. " or "Option 3: ")
    /// from a single already-split segment, so the tail passed back to the
    /// stream parser is just the segment's real content — never the header
    /// that introduced it. Mirrors `stripLeadingMarker`'s position-0-only
    /// matching, but against the one regex that matches this strategy.
    private func stripHeaderPrefix(_ segment: String, strategy: Strategy) -> String {
        let regex: NSRegularExpression?
        switch strategy {
        case .numbered: regex = Self.numberedListRegex
        case .labeled: regex = Self.labeledListRegex
        case .sentinel: regex = nil
        }
        guard let regex else { return segment }
        let ns = segment as NSString
        guard let match = regex.firstMatch(in: segment, range: NSRange(location: 0, length: ns.length)),
              match.range.location == 0 else { return segment }
        return ns.substring(from: match.range.length)
    }

    // MARK: - Splitting

    private func splitOnSentinel(_ text: String) -> [String] {
        let token = sentinel.trimmingCharacters(in: .whitespaces)
        var groups: [[String]] = [[]]
        for line in text.components(separatedBy: "\n") {
            if isSentinelLine(line.trimmingCharacters(in: .whitespaces), token: token) {
                groups.append([])
            } else {
                groups[groups.count - 1].append(line)
            }
        }
        return groups.map { $0.joined(separator: "\n") }
    }

    private func isSentinelLine(_ trimmed: String, token: String) -> Bool {
        guard !trimmed.isEmpty else { return false }
        if trimmed == token { return true }
        // Tolerate a line made only of the sentinel character, e.g. "######".
        if let first = token.first, token.allSatisfy({ $0 == first }) {
            return trimmed.allSatisfy { $0 == first }
        }
        return false
    }

    private func splitNumberedList(_ text: String) -> [String] {
        guard let regex = Self.numberedListRegex else { return [text] }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard matches.count >= 2 else { return [text] }

        var result: [String] = []
        for (index, match) in matches.enumerated() {
            let start = match.range.location
            let end = (index + 1 < matches.count) ? matches[index + 1].range.location : ns.length
            result.append(ns.substring(with: NSRange(location: start, length: end - start)))
        }
        return result
    }

    private func splitLabeledList(_ text: String) -> [String] {
        guard let regex = Self.labeledListRegex else { return [text] }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard matches.count >= 2 else { return [text] }

        var result: [String] = []
        for (index, match) in matches.enumerated() {
            let start = match.range.location
            let end = (index + 1 < matches.count) ? matches[index + 1].range.location : ns.length
            result.append(ns.substring(with: NSRange(location: start, length: end - start)))
        }
        return result
    }

    // MARK: - Cleaning

    internal func clean(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return "" }
        value = stripLeadingMarker(value)
        value = stripWrappingQuotes(value)
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func stripLeadingMarker(_ input: String) -> String {
        var result = input
        for regex in Self.leadingMarkerRegexes {
            let ns = result as NSString
            if let match = regex.firstMatch(in: result, range: NSRange(location: 0, length: ns.length)),
               match.range.location == 0 {
                result = ns.substring(from: match.range.length)
            }
        }
        return result
    }

    private func stripWrappingQuotes(_ input: String) -> String {
        let pairs: [(Character, Character)] = [("\"", "\""), ("'", "'"), ("\u{201C}", "\u{201D}"), ("\u{2018}", "\u{2019}")]
        for (open, close) in pairs where input.count >= 2 && input.first == open && input.last == close {
            return String(input.dropFirst().dropLast())
        }
        return input
    }
}
