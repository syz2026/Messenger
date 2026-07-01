import Foundation

/// Extracts plain text from a Messages `attributedBody` blob.
///
/// On macOS 26 (Tahoe) Apple stopped populating `message.text`; the message body
/// now lives only in `attributedBody`, a legacy `NSArchiver` "typedstream" blob
/// that `NSKeyedUnarchiver` cannot read. This is a focused, dependency-free port
/// of the well-tested `imessage-database` `streamtyped::parse` heuristic: it
/// locates the string payload between a start marker `[0x01, 0x2b]` (SOH, '+')
/// and an end marker `[0x86, 0x84]`, then trims the length-prefix bytes.
///
/// Scope: unstyled text (the common case). Attachment placeholders appear as
/// U+FFFC and app messages as U+FFFD, matching Messages itself.
public enum AttributedBodyDecoder {

    public enum DecodeError: Error, Equatable {
        case noStartPattern
        case noEndPattern
        case invalidPrefix
    }

    private static let startPattern: [UInt8] = [0x01, 0x2b]
    private static let endPattern: [UInt8] = [0x86, 0x84]

    /// Best-effort decode. Returns `nil` for blobs with no extractable text
    /// (tapbacks, stickers, attachment-only messages, or unparseable data).
    public static func decode(_ data: Data) -> String? {
        guard let text = try? parse(Array(data)) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : text
    }

    /// Throwing parse used by tests; mirrors the reference algorithm's error cases.
    public static func parse(_ input: [UInt8]) throws -> String {
        var stream = input

        // 1. Find the start pattern and drop everything up to and including it.
        guard let start = firstIndex(of: startPattern, in: stream) else {
            throw DecodeError.noStartPattern
        }
        stream.removeFirst(start + startPattern.count)

        // 2. Find the end pattern (searching from index 1, as in the reference,
        //    so an empty payload is treated as "no end pattern") and truncate.
        guard let end = firstIndex(of: endPattern, in: stream, from: 1) else {
            throw DecodeError.noEndPattern
        }
        stream = Array(stream[0..<end])

        // 3. Decode. A clean UTF-8 payload carries a single length-prefix char;
        //    a payload with a multi-byte length marker decodes lossily and
        //    carries three prefix chars.
        if let clean = String(bytes: stream, encoding: .utf8) {
            return try dropChars(1, from: clean)
        } else {
            let lossy = String(decoding: stream, as: UTF8.self)
            return try dropChars(3, from: lossy)
        }
    }

    private static func dropChars(_ offset: Int, from string: String) throws -> String {
        let characters = Array(string)
        guard offset <= characters.count else { throw DecodeError.invalidPrefix }
        return String(characters[offset...])
    }

    private static func firstIndex(of pattern: [UInt8], in bytes: [UInt8], from start: Int = 0) -> Int? {
        guard pattern.count <= bytes.count else { return nil }
        var i = max(0, start)
        let upper = bytes.count - pattern.count
        while i <= upper {
            var match = true
            for k in 0..<pattern.count where bytes[i + k] != pattern[k] {
                match = false
                break
            }
            if match { return i }
            i += 1
        }
        return nil
    }
}
